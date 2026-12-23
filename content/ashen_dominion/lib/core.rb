# frozen_string_literal: true

# Ashen Dominion: shared data and helpers. Everything the game's rules read
# comes from data/*.yml (gameplay definitions are data, not code); this
# file only loads it and offers lookups the other files share.
#
# Defined inside the pack's evaluation context, so a reload or copyover
# builds a fresh module from the current files: nothing is cached across
# reloads.

require "yaml"

# (1.0.13) Per-entity state that lives exactly as long as its entity: Ruby
# 3.3's ObjectSpace::WeakKeyMap, or on Ruby 3.1 and 3.2 (which YamiMUD
# supports, and which have no WeakKeyMap) the same kept on the object
# itself, so the value goes when the object does and never before. (A plain
# ObjectSpace::WeakMap would let the collector drop a value its key still
# needs.) Only [], []=, delete and key? are used.
class ADWeakKeyMap
  def self.new = defined?(ObjectSpace::WeakKeyMap) ? ObjectSpace::WeakKeyMap.new : super

  def initialize
    @ivar = :"@__ad_state_#{object_id}"
    @frozen = {} # (a frozen key can't carry it: kept by identity, rare)
  end

  def [](key)
    return @frozen[key.__id__] if key.frozen?

    key.instance_variable_defined?(@ivar) ? key.instance_variable_get(@ivar) : nil
  end

  def []=(key, value)
    return @frozen[key.__id__] = value if key.frozen?

    key.instance_variable_set(@ivar, value)
  end

  def key?(key) = key.frozen? ? @frozen.key?(key.__id__) : key.instance_variable_defined?(@ivar)

  def delete(key)
    return @frozen.delete(key.__id__) if key.frozen?
    return nil unless key.instance_variable_defined?(@ivar)

    key.remove_instance_variable(@ivar)
  end
end

module ADLib
  DATA_DIR = File.join(File.expand_path("..", __dir__), "data")

  def self.load(name) = YAML.safe_load_file(File.join(DATA_DIR, "#{name}.yml"), aliases: false) || {}

  SETTINGS = load("settings").freeze
  CIVS = load("civilizations").freeze
  PROFICIENCIES = load("proficiencies").freeze
  PASSIVES = load("passives").freeze
  HEIRLOOMS = load("heirlooms").freeze
  COMPANIONS = load("companions").freeze

  # (1.0.13) the technique roster (data/techniques.yml; lib/technique_gen.rb)
  TECHNIQUES = load("techniques").freeze
  PROGRESSION = load("progression").freeze # (1.0.13) codices, data cores, new kit, summoned allies

  # proficiency id => definition (with "category" and "id" filled in, and
  # 1.0.13's techniques added to its abilities)
  PROFS = PROFICIENCIES.reject { |k, _| k == "general" }.flat_map do |cat, profs|
    profs.map do |id, p|
      spec = TECHNIQUES.dig(cat, id)
      more = spec ? ADTechGen.abilities(id, spec, p, cat) : []
      [id, p.merge("id" => id, "category" => cat, "abilities" => Array(p["abilities"]) + more)]
    end
  end.to_h.freeze

  GENERAL_ABILITIES = Array(PROFICIENCIES["general"]).freeze

  # (1.0.13) combined techniques (data/combined_techniques.yml): id => ability,
  # each with "combined" (proficiency => stage) and "prof" (its base)
  Hash(load("campaigns")["quests"]).each { |k, q| ADTechGen::QUEST_NAMES[k.to_s] = q["name"].to_s }
  COMBINED = begin
    specs = TECHNIQUES.values.reduce({}, :merge)
    raw = PROFICIENCIES.reject { |k, _| k == "general" }.flat_map { |cat, ps| ps.map { |id, p| [id, p.merge("category" => cat)] } }.to_h
    Array(load("combined_techniques")["techniques"]).to_h do |row|
      a = ADTechGen.combined(row, specs, raw)
      [a["id"], a.merge("prof" => a["combined"].keys.first)]
    end.freeze
  end

  # (1.0.13) synchronized techniques (data/synchronized_techniques.yml): the
  # character's half, built as a combined technique, with "sync" (what the
  # companion brings: with, bond, stamina, part, modes). Learned only
  # together (lib/synchronized.rb), never from a trainer.
  SYNC_KEYS = %w[with bond stamina part modes].freeze
  SYNC_POWER = 0.9
  SYNC_COOLDOWN = 1.25
  SYNC = begin
    specs = TECHNIQUES.values.reduce({}, :merge)
    raw = PROFICIENCIES.reject { |k, _| k == "general" }.flat_map { |cat, ps| ps.map { |id, p| [id, p.merge("category" => cat)] } }.to_h
    Array(load("synchronized_techniques")["techniques"]).to_h do |row|
      id, name, req, arche, desc, opt = row
      opt = (opt || {}).transform_keys(&:to_s)
      sync = opt.slice(*SYNC_KEYS)
      %w[with bond stamina part].each { |k| raise ArgumentError, "#{id}: synchronized techniques need #{k}" unless sync[k] }
      a = ADTechGen.combined([id, name, req, arche, desc, opt.except(*SYNC_KEYS).merge("learn" => ["milestone"])], specs, raw)
      # the companion's half brings the rest: the character's is a little
      # lighter and slower than a combined technique's, so two acting as one
      # pay for it in tempo, not in raw numbers
      a["cooldown"] = (a["cooldown"].to_f * SYNC_COOLDOWN).round
      a["mult"] = (a["mult"] * SYNC_POWER).round(2) if a["mult"].to_f.positive?
      Array(a["damage"]).each { |d| d["base"] = d["base"].map { |x| (x * SYNC_POWER).round(1) } if d["base"].sum.to_f >= 10 }
      [a["id"], a.merge("prof" => a["combined"].keys.first, "learn" => ["together"], "sync" => sync)]
    end.freeze
  end

  # The skill (statistic of scope skill) a proficiency is.
  def self.skill_of(prof) = (PROFS.dig(prof.to_s, "reuse") || prof).to_s

  def self.abilities(prof) = Array(PROFS.dig(prof.to_s, "abilities"))
  def self.starters(prof) = abilities(prof).select { |a| a["starter"] }
  def self.all_abilities = PROFS.values.flat_map { |p| Array(p["abilities"]) } + GENERAL_ABILITIES

  def self.civ(id) = CIVS[id.to_s]
  def self.civ_ids = CIVS.keys
  def self.char_civ(entity) = entity["ad"].is_a?(Hash) ? entity["ad"]["civ"] : nil

  def self.setting(*path) = SETTINGS.dig(*path.map(&:to_s))

  def self.currency = setting(:currency)

  # "ad_catalog:water_cell*3" -> ["ad_catalog:water_cell", 3]
  def self.parse_item(spec)
    proto, n = spec.to_s.split("*", 2)
    [proto, (n || 1).to_i.clamp(1, 1000)]
  end

  # Spawns `spec` into `into` (a character, room or container), stacking a
  # quantity onto the one item when the prototype stacks.
  # Gives an item ("proto" or "proto*n"): all of it or (1.0.12) none, so a
  # failure part-way leaves nothing behind for a retry to give twice.
  def self.give(api, spec, into)
    proto, n = parse_item(spec)
    made = []
    item = api.spawn(proto, into: into)
    made << item
    return item if n == 1

    if api.gear.view(item).stackable
      api.gear.change_item(item) { |g| g["n"] = n }
    else
      (n - 1).times { made << api.spawn(proto, into: into) }
    end
    item
  rescue StandardError => e
    YamiMUD::Log.error("[ashen_dominion] could not give #{spec}: #{e.class}: #{e.message}")
    made.compact.each do |m|
      api.engine.world.destroy(m)
    rescue StandardError
      nil
    end
    nil
  end

  # The setup state of a character: which first-login steps are done.
  def self.state(entity)
    entity["ad"].is_a?(Hash) ? entity["ad"] : {}
  end

  def self.update_state(entity)
    s = state(entity).dup
    yield s
    entity["ad"] = s
  end

  def self.step_done?(entity, step) = Array(state(entity)["done"]).include?(step.to_s)

  def self.mark_step!(entity, step)
    update_state(entity) { |s| s["done"] = (Array(s["done"]) | [step.to_s]) }
  end

  def self.player?(entity) = entity.is_a?(YamiMUD::Character)

  def self.area_of(room) = room&.id.to_s.split(":").first
end

# The engine's ScriptAPI for global event hooks. Engine limitation (see
# docs/games/ASHEN_DOMINION.md): a pack's `on(:event)` hooks receive only
# the event, while timers, rules and actions receive the api. This finds
# it from the entity's session, or from the last timer or rule that ran.
module ADHooks
  @api = nil

  def self.remember(api)
    @api = api if api
    api
  end

  def self.api(entity = nil)
    s = entity.respond_to?(:session) ? entity.session : nil
    return remember(s.engine.api) if s.respond_to?(:engine) && s.engine

    @api
  end
end

every(1, name: "ashen dominion api") { |api| ADHooks.remember(api) }
