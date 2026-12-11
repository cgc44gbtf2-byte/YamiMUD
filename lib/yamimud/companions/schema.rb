# frozen_string_literal: true

module YamiMUD
  # Companions (0.26.0): pets, wild beasts, familiars, summons, spirits,
  # undead servants, constructs, golems, robots, drones, mercenaries,
  # recruited NPCs and rideable companions: one framework, all of it data.
  #
  # A companion is a world entity (an NPC, sometimes a mount) with
  # companion data of its own: owner, template, personality, bond, care,
  # level and growth, learned abilities, evolution, rebirth and ascension,
  # status. Its statistics, resources, equipment, appearance and combat are
  # the existing systems', never its owner's. Every category, template,
  # acquisition method, personality, growth profile, care need, bond
  # profile, ability, evolution, rebirth, fusion, breeding rule, summon,
  # synchronization, recovery policy and storage is a definition: declared
  # by content packs (Companions::PackDSL) and refined by builders as global
  # records in the Studio. Without definitions the system is dormant.
  # See docs/COMPANIONS.md.
  module Companions
    COND = { type: :json }.freeze
    COSTS = { type: :hash }.freeze # {money: {currency: n}, items: [{proto, qty}], resources: {resource: n}}
    METHODS = %w[tame capture hatch purchase quest contract summon craft manufacture recruit rescue breed admin].freeze
    MODES = %w[passive defensive aggressive protective support autonomous manual guard scout patrol].freeze
    OUTCOMES = %w[incapacitate retreat dismiss injury death recall reconstruct terminate].freeze

    KINDS = {
      category: { record: "companion_category", dsl: :companion_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "capacity" => { type: :id },
        "max_owned" => { type: :int, min: 0, max: 1000 }, "max_active" => { type: :int, min: 0, max: 100 },
        "recovery" => { type: :id, ref: :recovery }, "storage" => { type: :ids }, "temporary" => { type: :bool },
        "transferable" => { type: :bool }, "breedable" => { type: :bool }, "telepathic" => { type: :bool },
        "order" => { type: :int }
      } },
      template: { record: "companion_template", dsl: :companion_template, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "inherits" => { type: :id, ref: :template },
        "category" => { type: :id, ref: :category }, "species" => { type: :refs }, "proto" => { type: :ref },
        "stats" => { type: :hash }, "growth" => { type: :id, ref: :growth }, "personalities" => { type: :ids, ref: :personality },
        "abilities" => { type: :ids, ref: :ability }, "starting" => { type: :ids, ref: :ability },
        "ability_slots" => { type: :int, min: 0, max: 100 }, "learn" => COND, "care" => { type: :ids, ref: :care },
        "behavior" => { type: :choice, in: MODES }, "modes" => { type: :ids }, "bond" => { type: :id, ref: :bond },
        "rebirth" => { type: :id, ref: :rebirth }, "ascension" => { type: :id, ref: :rebirth },
        "bind" => { type: :bool }, "transferable" => { type: :bool }, "acquire" => COND, "summon" => COND,
        "fx" => { type: :ids }, "appearance" => { type: :hash }, "layout" => { type: :id }, "levels" => { type: :hash },
        "mount" => COND, "props" => { type: :hash }, "recovery" => { type: :id, ref: :recovery }, "order" => { type: :int }
      } },
      acquisition: { record: "companion_acquisition", dsl: :companion_acquisition, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "method" => { type: :choice, in: METHODS },
        "templates" => { type: :ids, ref: :template }, "targets" => { type: :refs }, "requires" => COND,
        "target_requires" => COND, "costs" => COSTS, "tools" => { type: :refs }, "bait" => { type: :refs },
        "trust" => { type: :hash }, "chance" => { type: :num, min: 0, max: 1 }, "skill" => { type: :hash },
        "duration" => { type: :num, min: 0, max: 86_400 }, "interrupt" => { type: :ids }, "failure" => { type: :hash },
        "npcs" => { type: :refs }, "retain" => { type: :bool }, "egg" => { type: :ref }, "incubation" => { type: :num, min: 0, max: 31_536_000 },
        "station" => { type: :id }, "environment" => COND, "wage" => { type: :hash }, "order" => { type: :int }
      } },
      personality: { record: "companion_personality", dsl: :companion_personality, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "obey" => { type: :num, min: -1, max: 1 },
        "combat_behavior" => { type: :id }, "follow" => { type: :bool }, "assist" => { type: :bool },
        "foods" => { type: :refs }, "order" => { type: :int }
      } },
      growth: { record: "companion_growth", dsl: :companion_growth, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "mode" => { type: :choice, in: %w[fixed random] },
        "per_level" => { type: :hash }, "affinity" => { type: :hash }, "training" => { type: :hash }, "train_limit" => { type: :int, min: 0, max: 100_000 },
        "cap" => { type: :hash }, "diminish" => { type: :hash }, "rule" => { type: :id }, "order" => { type: :int }
      } },
      care: { record: "companion_care", dsl: :companion_care, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "max" => { type: :num, min: 1, max: 100_000 },
        "decay" => { type: :num, min: 0, max: 100_000 }, "foods" => { type: :refs }, "tags" => { type: :ids },
        "restore" => { type: :num, min: 0, max: 100_000 }, "low" => { type: :num, min: 0, max: 100_000 },
        "obey" => { type: :num, min: -1, max: 0 }, "bond_loss" => { type: :num, min: 0, max: 1000 },
        "offline" => { type: :num, min: 0, max: 1 }, "npcs" => { type: :refs }, "costs" => COSTS, "order" => { type: :int }
      } },
      bond: { record: "companion_bond", dsl: :companion_bond, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "max" => { type: :num, min: 1, max: 1_000_000 },
        "milestones" => { type: :hash }, "gains" => { type: :hash }, "losses" => { type: :hash }, "obey" => { type: :num, min: 0, max: 1 },
        "order" => { type: :int }
      } },
      ability: { record: "companion_ability", dsl: :companion_ability, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: %w[active passive cooperative] },
        "action" => { type: :id }, "mods" => { type: :list }, "requires" => COND, "slots" => { type: :int, min: 0, max: 100 },
        "learn" => { type: :hash }, "mastery" => { type: :list }, "order" => { type: :int }
      } },
      evolution: { record: "companion_evolution", dsl: :companion_evolution, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "from" => { type: :ids, ref: :template },
        "to" => { type: :id, ref: :template }, "requires" => COND, "costs" => COSTS, "npcs" => { type: :refs },
        "reversible" => { type: :bool }, "mods" => { type: :hash }, "grants" => { type: :ids, ref: :ability }, "order" => { type: :int }
      } },
      rebirth: { record: "companion_rebirth", dsl: :companion_rebirth, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: %w[rebirth ascension] },
        "requires" => COND, "costs" => COSTS, "resets" => { type: :ids }, "retain" => { type: :num, min: 0, max: 1 },
        "growth_bonus" => { type: :num, min: 0, max: 10 }, "max" => { type: :int, min: 1, max: 1000 }, "mods" => { type: :hash },
        "fx" => { type: :ids }, "order" => { type: :int }
      } },
      fusion: { record: "companion_fusion", dsl: :companion_fusion, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: %w[fusion augmentation] },
        "sources" => { type: :ids, ref: :template }, "result" => { type: :id, ref: :template }, "item" => { type: :ref },
        "requires" => COND, "costs" => COSTS, "chance" => { type: :num, min: 0, max: 1 },
        "failure" => { type: :choice, in: %w[keep lose_item lose_one lose_all] }, "inherit" => { type: :hash }, "mods" => { type: :hash },
        "max" => { type: :int, min: 1, max: 100 }, "fx" => { type: :ids }, "order" => { type: :int }
      } },
      breeding: { record: "companion_breeding", dsl: :companion_breeding, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "templates" => { type: :ids, ref: :template },
        "result" => { type: :id, ref: :template }, "egg" => { type: :ref }, "incubation" => { type: :num, min: 0, max: 31_536_000 },
        "cooldown" => { type: :num, min: 0, max: 31_536_000 }, "requires" => COND, "costs" => COSTS, "inherit" => { type: :hash },
        "mutation" => { type: :hash }, "max_generation" => { type: :int, min: 1, max: 1000 }, "order" => { type: :int }
      } },
      summon: { record: "companion_summon", dsl: :companion_summon, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "template" => { type: :id, ref: :template },
        "duration" => { type: :num, min: 0, max: 86_400 }, "upkeep" => { type: :hash }, "costs" => COSTS, "requires" => COND,
        "environment" => COND, "max" => { type: :int, min: 1, max: 100 }, "concentration" => { type: :bool },
        "persistent" => { type: :bool }, "order" => { type: :int }
      } },
      sync: { record: "companion_sync", dsl: :companion_sync, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "templates" => { type: :ids, ref: :template },
        "requires" => COND, "bond" => { type: :num, min: 0, max: 1_000_000 }, "duration" => { type: :num, min: 1, max: 86_400 },
        "cooldown" => { type: :num, min: 0, max: 86_400 }, "costs" => COSTS, "owner_mods" => { type: :list },
        "companion_mods" => { type: :list }, "senses" => { type: :ids }, "share_damage" => { type: :num, min: 0, max: 0.9 },
        "fx" => { type: :ids }, "order" => { type: :int }
      } },
      recovery: { record: "companion_recovery", dsl: :companion_recovery, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "outcome" => { type: :choice, in: OUTCOMES },
        "delay" => { type: :num, min: 0, max: 31_536_000 }, "npcs" => { type: :refs }, "items" => { type: :refs },
        "station" => { type: :id }, "costs" => COSTS, "health" => { type: :num, min: 1, max: 100 }, "bond_loss" => { type: :num, min: 0, max: 1000 },
        "permanent" => { type: :bool }, "order" => { type: :int }
      } },
      storage: { record: "companion_storage", dsl: :companion_storage, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rooms" => { type: :refs }, "npcs" => { type: :refs },
        "hold" => { type: :ref }, "categories" => { type: :ids, ref: :category }, "capacity" => { type: :int, min: 1, max: 10_000 },
        "fee" => { type: :hash }, "care" => { type: :num, min: 0, max: 1 }, "order" => { type: :int }
      } },
      policy: { record: "companion_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "max_owned" => { type: :int, min: 0, max: 10_000 }, "max_active" => { type: :hash },
        "limbo" => { type: :ref }, "obey" => { type: :num, min: 0, max: 1 }, "control_stats" => { type: :hash },
        "command_cooldown" => { type: :num, min: 0, max: 600 }, "kill_xp" => { type: :num, min: 0, max: 1_000_000 },
        "levels" => { type: :hash }, "shared_account" => { type: :bool }, "offer_seconds" => { type: :num, min: 5, max: 3600 },
        "scout_seconds" => { type: :num, min: 1, max: 600 }, "patrol_seconds" => { type: :num, min: 5, max: 3600 },
        "max_eggs" => { type: :int, min: 0, max: 1000 }, "protocol_interval" => { type: :num, min: 0.1, max: 60 },
        "bond_time" => { type: :num, min: 0, max: 1000 }, "max_summons" => { type: :int, min: 0, max: 100 }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "max_owned" => 10, "max_active" => { "default" => 2 }, "limbo" => nil, "obey" => 0.75,
      "control_stats" => { "intelligence" => 0.002 }, "command_cooldown" => 2.0, "kill_xp" => 10.0,
      "levels" => { "curve" => { "type" => "exponential", "base" => 100, "factor" => 1.25, "round" => true }, "max" => 50 },
      "shared_account" => false, "offer_seconds" => 60.0, "scout_seconds" => 20.0, "patrol_seconds" => 30.0, "max_eggs" => 10,
      "protocol_interval" => 1.0, "bond_time" => 1.0, "max_summons" => 3
    }.freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids, :refs then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v)
      return Gear.json_value(v, name) if spec[:type] == :json
      return Gear.json_value(v, name).tap { |x| raise ValidationError, "#{name} must be a list" unless x.is_a?(Array) } if spec[:type] == :list

      Gear.field(name, spec, v)
    end

    # Studio record form checks (shape only; references when the draft is built).
    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        field(k, f, v)
      end
      Registry.check_shape!(kind, rec)
      rec
    end

    # A condition object (requirements): Gear::Conditions keys, checked by
    # that system when evaluated, plus the companion keys below.
    COMPANION_CONDS = %w[level bond bond_milestone template category stage ascension rebirths evolved trust health_below
                         health_above owned_by_actor wild species companion_stat ability].freeze
  end
end
