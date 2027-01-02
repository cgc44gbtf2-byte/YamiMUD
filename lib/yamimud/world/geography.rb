# frozen_string_literal: true

module YamiMUD
  # A node of the geographical hierarchy above areas: by default a universe,
  # galaxy, star system, world, planet, continent, region or zone, any of which
  # may be left out (configurable with world.hierarchy; packs add levels with
  # world_level). Zones
  # carry inherited environment attributes, world rules, restrictions,
  # owners (accounts that may build anywhere beneath), and builder-authored
  # records (factions, world events, ...).
  class Zone
    attr_reader :key, :level, :env, :rules, :restrictions, :owners, :records
    attr_accessor :name, :description, :parent, :props

    def self.from_h(h)
      zone = new(key: h.fetch("key"), level: h.fetch("level"), name: h["name"] || h["key"], parent: h["parent"])
      zone.description = h["description"].to_s
      zone.replace_env(Attributes.read(h, "env", "env_map"))
      zone.replace_rules(h["rules"] || {})
      zone.replace_restrictions(h["restrictions"] || [])
      zone.replace_owners(h["owners"] || [])
      zone.props = Props.check!(Attributes.bare(h["props"]))
      zone.records.replace(Records.check_all(h["records"] || {}))
      zone
    end

    def initialize(key:, level:, name:, parent: nil)
      raise ValidationError, "invalid zone key #{key.inspect}" unless ID.key?(key.to_s)

      @key = key.to_s
      @level = level.to_s
      @name = name.to_s[0, Entity::MAX_NAME]
      @parent = parent&.to_s
      @description = ""
      @env = {}
      @rules = {}
      @restrictions = []
      @owners = []
      @props = {}
      @records = {}
    end

    def replace_env(h) = (@env = Attributes.check_hash(h, inheritable_only: true).freeze)
    def replace_rules(h) = (@rules = Attributes.check_rules(h).freeze)
    def replace_restrictions(list) = (@restrictions = Attributes.check_flags(list).freeze)
    def replace_owners(list) = (@owners = Array(list).map { |o| o.to_s.downcase }.uniq.sort.freeze)

    def to_h
      older, newer, copy = Attributes.split(env)
      { "key" => key, "level" => level, "name" => name, "parent" => parent, "description" => description,
        "env" => older, "env_map" => newer, "rules" => rules, "restrictions" => restrictions, "owners" => owners, "props" => Attributes.with_copy(props, copy),
        "records" => records }.reject { |_, v| v.nil? || v == "" || (v.respond_to?(:empty?) && v.empty?) }
    end
  end

  # The zone tree. Saved as world/geography.json together with builder-made
  # terrain definitions and global records (templates, ...).
  class Geography
    FILE = "world/geography.json"
    FORMAT = 1
    DEFAULT_LEVELS = %w[universe world continent region].freeze
    # What a game starts with (world.hierarchy): any of these may stay unused.
    ALL_LEVELS = %w[universe galaxy star_system world planet continent region zone].freeze

    attr_reader :levels, :zones, :terrains, :records, :dirty, :def_version

    # Like Area: setting dirty bumps the definition version that geography
    # drafts compare against to detect live edits.
    def dirty=(value)
      @dirty = value
      return unless value

      World.dirty_mark!
      @def_version += 1
    end

    def mark_unsaved! = (World.dirty_mark! && (@dirty = true))

    # A detached copy (geography drafts, revisions) with the same levels.
    def self.detached(doc, levels:)
      new(levels: levels).load(JSON.parse(JSON.generate(doc)), strict: true)
    end

    def copy = Geography.detached(to_h, levels: levels)

    # Makes this geography's contents those of `other` (publish, rollback).
    def replace_with(other)
      @zones = other.zones
      @terrains = other.terrains
      @records = other.records
      self.dirty = true
      self
    end

    def initialize(levels: DEFAULT_LEVELS)
      @levels = Array(levels).map(&:to_s).freeze
      raise ConfigError, "world.hierarchy needs at least one level" if @levels.empty?

      @zones = {}
      @terrains = {} # builder-defined terrain data: id => hash (see Terrain)
      @records = {}  # global records: type => { id => record }
      @dirty = false
      @def_version = 0
    end

    # Another order or number of levels (packs may add some: world_level).
    # Zones keep the level they have.
    def levels=(list)
      list = Array(list).map(&:to_s).uniq
      @levels = list.freeze unless list.empty?
    end

    def level_index(level) = @levels.index(level.to_s)
    def [](key) = @zones[key.to_s]
    def key?(key) = @zones.key?(key.to_s)

    def create(key, level:, name:, parent: nil)
      raise ValidationError, "zone '#{key}' already exists" if key?(key)
      raise ValidationError, "unknown level '#{level}' (levels: #{@levels.join(', ')})" unless level_index(level)

      check_parent!(level, parent)
      zone = Zone.new(key: key, level: level, name: name, parent: parent)
      @zones[zone.key] = zone
      @dirty = true
      World.dirty_mark!
      zone
    end

    def check_parent!(level, parent)
      return if parent.nil?

      pz = self[parent] or raise ValidationError, "no zone '#{parent}'"
      return if level_index(pz.level) < level_index(level)

      raise ValidationError, "a #{level} cannot be inside a #{pz.level} (order: #{@levels.join(' > ')})"
    end

    # Moves a zone under another parent (nil = top level). Refuses cycles.
    def reparent(zone, parent)
      check_parent!(zone.level, parent)
      walk = parent
      while walk
        raise ValidationError, "#{zone.key} cannot be placed inside itself" if walk == zone.key

        walk = self[walk]&.parent
      end
      zone.parent = parent
      World.dirty_mark!
      @dirty = true
    end

    def remove(key)
      raise ValidationError, "zone '#{key}' has child zones" if @zones.each_value.any? { |z| z.parent == key.to_s }

      @dirty = true
      World.dirty_mark!
      @zones.delete(key.to_s)
    end

    def children(key) = @zones.each_value.select { |z| z.parent == key&.to_s }.sort_by(&:key)
    def roots = children(nil)

    # [zone, parent, grandparent, ...]
    def ancestors(key)
      chain = []
      seen = {}
      z = self[key]
      while z && !seen[z.key]
        seen[z.key] = true
        chain << z
        z = self[z.parent]
      end
      chain
    end

    def ancestor_at(key, level) = ancestors(key).find { |z| z.level == level.to_s }

    def to_h
      out = { "format" => FORMAT, "version" => def_version, "levels" => levels,
              "zones" => @zones.values.sort_by(&:key).map(&:to_h), "terrains" => @terrains, "records" => @records }
      # (a terrain's map layer is kept apart: earlier versions do not know the
      # field; and a second time among the records, which they do not lose)
      layers = @terrains.filter_map { |id, t| [id, t["layer"]] if t["layer"] }.to_h
      return out if layers.empty?

      out.merge("terrains" => @terrains.transform_values { |t| t.except("layer") }, "terrain_layers" => layers,
                "records" => @records.merge(Attributes::COPY => { "terrain_layers" => layers }))
    end

    # strict: a document being checked (draft, revision): problems are kept
    # for the validator instead of being repaired with a warning.
    def load(h, strict: false)
      return self unless h.is_a?(Hash)

      h = Attributes.settled(h)
      @def_version = h["version"].to_i

      Array(h["zones"]).each do |zh|
        zone = Zone.from_h(zh)
        unless level_index(zone.level)
          Log.warn("geography: zone #{zone.key} has unknown level '#{zone.level}'; kept as-is") unless strict
        end
        @zones[zone.key] = zone
      end
      @zones.each_value do |z|
        next if strict || z.parent.nil? || key?(z.parent)

        Log.warn("geography: zone #{z.key} has missing parent #{z.parent}; treated as top level")
        z.parent = nil
      end
      kept = (h["records"] || {})[Attributes::COPY]
      kept = kept["terrain_layers"] if kept.is_a?(Hash)
      layers = h["terrain_layers"] || (kept.is_a?(Hash) ? kept.select { |_, l| Attributes::ID.match?(l.to_s) } : {})
      (h["terrains"] || {}).each { |id, t| @terrains[id] = Terrain.check_data(id, layers[id] ? t.merge("layer" => layers[id]) : t) }
      @records = Records.check_all((h["records"] || {}).except(Attributes::COPY))
      # (saved by 1.1.4, without the copies: saved again, with them)
      mark_unsaved! if !strict && (Array(h["zones"]).any? { |z| Attributes.uncopied?(z, "env_map") } || (h["terrain_layers"] && kept.nil?))
      self
    end
  end
end
