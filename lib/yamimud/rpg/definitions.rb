# frozen_string_literal: true

module YamiMUD
  # The Universal RPG Library: configurable statistics for players and NPCs.
  #
  # The engine knows no statistics of its own. Content packs declare them
  # (see RPG::PackDSL and content/rpg), builders refine them in the World
  # Building Studio (global records of the types in RECORD_TYPES), and the
  # library computes natural and effective values, ranks and modifiers. With
  # no statistics declared the library stays dormant and the engine runs as
  # before.
  #
  # Statistics never depend on one another: modifiers are numbers, never
  # formulas over other statistics, so no value can be circular.
  module RPG
    ID = /\A[a-z][a-z0-9_]{0,31}\z/
    OPS = %w[add percent mult override].freeze
    STACKING_MODES = %w[stack highest lowest latest unique].freeze
    GROUP_BY = %w[definition source category id].freeze
    # permanent:  saved; never expires (permanent bonuses)
    # persistent: saved; expires at a wall-clock time, also while the server is down
    # session:    saved, but dropped by a cold start (kept through copyover)
    # transient:  never saved; gone after a restart or copyover
    PERSISTENCE = %w[permanent persistent session transient].freeze
    ROUNDING = %w[none round floor ceil].freeze
    PERCENT_MODES = %w[additive compound].freeze
    # Where modifiers come from. Future systems (equipment, traits, races,
    # classes, transformations, abilities) apply their modifiers under these
    # categories; packs may declare more (modifier_source).
    SOURCE_CATEGORIES = %w[permanent temporary equipment passive trait race class transformation ability
                           environment admin companion skill].freeze
    MAX_ABS = 1.0e12
    MAX_DURATION = 10 * 365 * 86_400.0 # ten years

    module_function

    def number(v, name)
      f = case v
          when Integer, Float then v.to_f
          when String then Float(v.strip, exception: false)
          end
      raise ValidationError, "#{name} must be a number" if f.nil?
      raise ValidationError, "#{name} must be a finite number" unless f.finite?
      raise ValidationError, "#{name} is out of range (±#{MAX_ABS.to_i})" if f.abs > MAX_ABS

      f
    end

    def id!(v, name)
      s = v.to_s.downcase
      raise ValidationError, "#{name} must be an identifier (a-z, 0-9, _)" unless ID.match?(s)

      s
    end

    # Form checks of the studio's statistic records (Records.check); how they
    # fit with the other definitions is checked when a geography draft is
    # validated (Library#check_records).
    def check_record(type, rec)
      case type
      when "statistic"
        rec["abbrev"] && rec["abbrev"].length > 6 && raise(ValidationError, "abbrev is at most 6 characters")
        rec["decimals"] && !rec["decimals"].between?(0, 6) && raise(ValidationError, "decimals is 0-6")
      when "rank_ladder"
        check_choice(rec["kind"], %w[thresholds levels], "kind") if rec["kind"]
        (rec["thresholds"] || {}).each { |n, v| number(v, "threshold of #{n}") }
      when "stat_modifier"
        check_choice(rec["op"], OPS, "op") if rec["op"]
        check_choice(rec["persistence"], PERSISTENCE, "persistence") if rec["persistence"]
        Modifier.check_value(rec["op"] || "add", rec["value"].to_f) if rec["value"]
      when "stacking_policy"
        check_choice(rec["mode"], STACKING_MODES, "mode") if rec["mode"]
        check_choice(rec["group_by"], GROUP_BY, "group_by") if rec["group_by"]
      when "stat_policy"
        rec["order"] && rec["order"].sort != OPS.sort && raise(ValidationError, "order lists #{OPS.join(', ')} once each")
        check_choice(rec["rounding"], ROUNDING, "rounding") if rec["rounding"]
        check_choice(rec["percent_mode"], PERCENT_MODES, "percent_mode") if rec["percent_mode"]
      end
      rec
    end

    def check_choice(v, list, name)
      s = v.to_s
      raise ValidationError, "#{name} must be one of #{list.join(', ')}" unless list.include?(s)

      s
    end

    # scope: "all" (every entity with statistics that has no profile
    # excluding it: players, NPCs) or "profile" (only entities whose
    # statistic profile lists it: a vehicle's Mobility, a mech's Reactor
    # Output).
    # (1.0.0) "skill": a skill (docs/SKILLS.md), which an entity has only
    # once it has learned it or something grants it access.
    SCOPES = %w[all profile skill].freeze

    Statistic = Struct.new(:id, :name, :abbrev, :description, :category, :start, :min, :max, :ranks, :decimals,
                           :order, :origin, :scope, :skill, keyword_init: true) do
      def clamp(v) = v.clamp(min, max)
      def profile_only? = scope == "profile"
      def skill? = scope == "skill"

      def to_h
        { "id" => id, "name" => name, "abbrev" => abbrev, "description" => description, "category" => category,
          "start" => start, "min" => min, "max" => max, "ranks" => ranks, "decimals" => decimals,
          "order" => order, "origin" => origin, "scope" => scope || "all" }.merge(skill ? { "skill" => skill } : {})
      end
    end

    # (1.0.0) A technique, spell, ability, stance or anything else a game
    # calls one, that skills open (docs/SKILLS.md#techniques): what it
    # needs (skills at a value or rank, AND/OR, any condition), how it is
    # learned (auto, trainer, book, quest, equipment, script) and the
    # combat action it is, if any. (1.0.13) hint: how a player learns it,
    # in the game's words, shown instead of the mode's ("from a codex").
    # learn_requires: a condition for learning only (standing with a
    # civilization, say); once learned, using it never asks it again.
    Technique = Struct.new(:id, :name, :kind, :description, :skills, :any_skills, :requires, :mode, :action, :quest,
                           :equipment, :order, :origin, :effects, :hint, :learn_requires, keyword_init: true) do
      def to_h
        { "id" => id, "name" => name, "kind" => kind, "description" => description, "skills" => skills,
          "any_skills" => any_skills, "requires" => requires, "mode" => mode, "action" => action, "quest" => quest,
          "equipment" => equipment, "order" => order, "origin" => origin, "effects" => (effects.nil? || effects.empty? ? nil : effects),
          "hint" => hint, "learn_requires" => learn_requires }.compact
      end
    end

    # (1.0.0) What an NPC trainer teaches (docs/SKILLS.md#trainers):
    # skills (up to a value, for a fee and materials, under conditions),
    # techniques, and the NPC prototypes that offer it.
    Trainer = Struct.new(:id, :name, :npcs, :skills, :techniques, :requires, :fee, :materials, :order, :origin,
                         keyword_init: true) do
      def to_h
        { "id" => id, "name" => name, "npcs" => npcs, "skills" => skills, "techniques" => techniques,
          "requires" => requires, "fee" => fee, "materials" => materials, "order" => order, "origin" => origin }.compact
      end
    end

    # A statistic profile: which statistics and resources a kind of entity
    # has (a horse, a mech, a spacecraft), their starting values, caps, and
    # how they may improve. Prototypes name one ("stat_profile"); entities
    # without one have every statistic of scope "all", as before.
    #
    #   stats:       {id => start or nil (the statistic's own start)}
    #   resources:   {id => max | {"max", "start"} | nil (definition's)}
    #   caps:        {id => [min, max]} narrower than the statistic's range
    #   progression: training (any progression), upgrades (only through
    #                upgrades: modifiers and Library#progress(via: :upgrade)),
    #                none
    #   exclusive:   true: statistics and resources not listed are absent
    PROGRESSIONS = %w[training upgrades none].freeze

    Profile = Struct.new(:id, :name, :description, :stats, :resources, :caps, :progression, :exclusive, :origin,
                         keyword_init: true) do
      def to_h
        { "id" => id, "name" => name, "description" => description, "stats" => stats, "resources" => resources,
          "caps" => caps, "progression" => progression, "exclusive" => exclusive, "origin" => origin }
      end
    end

    Category = Struct.new(:id, :name, :description, :order, :origin, :skill, keyword_init: true) do
      def to_h = { "id" => id, "name" => name, "description" => description, "order" => order, "origin" => origin }.merge(skill ? { "skill" => true } : {})
    end

    # Ranks are only names for numbers: a statistic's value is what counts.
    #   thresholds: ordered [name, lowest value] pairs (E 0, E+ 10, D 20, ...)
    #   levels:     numbered levels from `start`, one every `step` (Level 1, 2, ...)
    RankLadder = Struct.new(:id, :name, :kind, :ranks, :start, :step, :max_level, :label, :origin,
                            keyword_init: true) do
      Rank = Struct.new(:name, :index, :floor, :next_at)

      def rank_of(value)
        if kind == "levels"
          n = value < start ? 0 : ((value - start) / step).floor
          n = n.clamp(0, max_level - 1)
          floor = start + (n * step)
          nxt = n + 1 < max_level ? floor + step : nil
          return Rank.new(format(label, n + 1), n, floor, nxt)
        end
        i = (ranks.bsearch_index { |(_, t)| t > value } || ranks.size) - 1
        i = 0 if i.negative?
        Rank.new(ranks[i][0], i, ranks[i][1], ranks[i + 1]&.last)
      end

      def size = kind == "levels" ? max_level : ranks.size

      def to_h
        { "id" => id, "name" => name, "kind" => kind, "ranks" => ranks, "start" => start, "step" => step,
          "max_level" => max_level, "label" => label, "origin" => origin }.compact
      end
    end

    ModifierDef = Struct.new(:id, :name, :stat, :target, :op, :value, :category, :stacking, :priority, :duration,
                             :persistence, :description, :origin, keyword_init: true) do
      def to_h
        { "id" => id, "name" => name, "stat" => stat, "target" => target, "op" => op, "value" => value, "category" => category,
          "stacking" => stacking, "priority" => priority, "duration" => duration, "persistence" => persistence,
          "description" => description, "origin" => origin }.compact
      end
    end

    # How modifiers that share a group combine:
    #   stack (all count, up to max_stacks), highest, lowest, latest, unique
    #   (a second one is refused). The group is per statistic and operation,
    #   further split by `group_by`: definition, source, category or id.
    StackingPolicy = Struct.new(:id, :mode, :group_by, :max_stacks, :origin, keyword_init: true) do
      def to_h = { "id" => id, "mode" => mode, "group_by" => group_by, "max_stacks" => max_stacks, "origin" => origin }.compact
    end

    # Calculation: natural = base + progression (clamped). Effective = the
    # natural value with the active modifiers applied operation by operation
    # in `order` (within one operation by priority, then id), then clamped
    # and rounded.
    Policy = Struct.new(:order, :percent_mode, :rounding, :decimals, :default_stacking, :origin, keyword_init: true) do
      def to_h
        { "order" => order, "percent_mode" => percent_mode, "rounding" => rounding, "decimals" => decimals,
          "default_stacking" => default_stacking, "origin" => origin }
      end
    end

    # -- resources (0.12.0) ----------------------------------------------------------------

    # What a modifier changes: a statistic, or a resource's maximum,
    # regeneration rate or decay rate (the same calculation either way).
    MODIFIER_TARGETS = %w[stat max regen decay].freeze
    # What happens to the current value when the effective maximum changes:
    #   value      keep the current value (clamped to the new maximum)
    #   percent    keep the same fraction of the maximum
    #   difference move the current value by the change of the maximum
    CAPACITY_POLICIES = %w[value percent difference].freeze
    MAX_RATE = 1.0e9

    # A resource: current value between `min` and the effective maximum.
    #   max   base maximum capacity (NPC prototypes and individuals may override it)
    #   limit the most the effective maximum can become
    #   start "full", a number or "NN%" of the maximum
    ResourceDef = Struct.new(:id, :name, :abbrev, :description, :order, :max, :min, :limit, :start, :decimals,
                             :color, :capacity_policy, :players, :npcs, :regen, :thresholds, :costs, :origin, :capacity,
                             keyword_init: true) do
      # `capacity`: the maximum as the modifier calculation sees it (a
      # Statistic from 0 to `limit`), built with the definition.
      def start_value(maximum)
        case start
        when "full" then maximum
        when /\A(\d+(?:\.\d+)?)%\z/ then maximum * ::Regexp.last_match(1).to_f / 100.0
        else start.to_f.clamp(min, maximum)
        end
      end

      def to_h
        { "id" => id, "name" => name, "abbrev" => abbrev, "description" => description, "order" => order,
          "max" => max, "min" => min, "limit" => limit, "start" => start, "decimals" => decimals, "color" => color,
          "capacity_policy" => capacity_policy, "players" => players, "npcs" => npcs, "regen" => regen,
          "thresholds" => thresholds.map(&:to_h), "costs" => costs, "origin" => origin }
      end
    end

    # How a resource recovers (or decays) over time; computed lazily.
    #   rate        per second (passive), or `amount` every `interval` seconds
    #   delay       seconds after the last consumption before recovery starts
    #   rest        position => factor ("sit" => 1.5, "sleep" => 3)
    #   environment "terrain:water" | "condition:foggy" | "flag:safe" | "indoors" => factor
    #   requires    conditions for any recovery: "resting", "!resting", "flag:safe", "terrain:x", "condition:x"
    #   offline     recover while a player is offline (offline_factor of the rate)
    #   decay       per second, always (Rage fading, Hunger growing as a resource emptying)
    RegenPolicy = Struct.new(:id, :rate, :interval, :amount, :delay, :rest, :environment, :requires, :offline,
                             :offline_factor, :decay, :origin, keyword_init: true) do
      def to_h
        { "id" => id, "rate" => rate, "interval" => interval, "amount" => amount, "delay" => delay, "rest" => rest,
          "environment" => environment, "requires" => requires, "offline" => offline,
          "offline_factor" => offline_factor, "decay" => decay, "origin" => origin }
      end
    end
    REGEN_RATE = Statistic.new(id: "regen", name: "regeneration", abbrev: "REG", description: "", category: nil, start: 0,
                               min: 0.0, max: MAX_RATE, ranks: nil, decimals: 6, order: 0, origin: "engine").freeze

    # A named range of a resource: "critical" below 25%, "exhausted" at 0.
    # While inside it the entity carries its flags (rpg.resource_flags) and
    # may not use the listed commands ("move" means walking).
    Threshold = Struct.new(:id, :name, :at, :percent, :below, :restrict, :flags, :message, keyword_init: true) do
      def value(maximum) = percent ? maximum * at / 100.0 : at
      def inside?(v, maximum) = below ? v <= value(maximum) + 1e-9 : v >= value(maximum) - 1e-9

      def to_h
        { "id" => id, "name" => name, (below ? "below" : "above") => percent ? "#{at}%" : at,
          "restrict" => restrict, "flags" => flags, "message" => message }.compact
      end
    end

    DEFAULT_POLICY = { "order" => OPS, "percent_mode" => "additive", "rounding" => "round", "decimals" => 0,
                       "default_stacking" => "stack" }.freeze
    BUILTIN_STACKING = {
      "stack" => { "mode" => "stack", "group_by" => "id" },
      "highest" => { "mode" => "highest", "group_by" => "definition" },
      "lowest" => { "mode" => "lowest", "group_by" => "definition" },
      "latest" => { "mode" => "latest", "group_by" => "definition" },
      "unique" => { "mode" => "unique", "group_by" => "definition" }
    }.freeze

    # Builder-editable definitions (global records; geography drafts,
    # revisions, publishing and rollback apply). A record with enabled: false
    # removes the definition of that id.
    RECORD_TYPES = {
      "statistic" => { "name" => :string, "abbrev" => :string, "description" => :text, "category" => :id,
                       "start" => :num, "min" => :num, "max" => :num, "ranks" => :id, "decimals" => :int,
                       "order" => :int, "scope" => :id, "enabled" => :bool, "notes" => :text,
                       "skill" => :hash }, # (1.0.0) a skill's own fields (docs/SKILLS.md)
      "stat_profile" => { "name" => :string, "description" => :text, "stats" => :hash, "resources" => :hash,
                          "caps" => :hash, "progression" => :id, "exclusive" => :bool, "enabled" => :bool, "notes" => :text },
      "stat_category" => { "name" => :string, "description" => :text, "order" => :int, "enabled" => :bool, "skill" => :bool },
      # (1.0.0) skills (docs/SKILLS.md)
      "skill_technique" => { "name" => :string, "kind" => :id, "description" => :text, "skills" => :hash, "any_skills" => :list,
                             "requires" => :json, "mode" => :id, "action" => :id, "quest" => :id, "equipment" => :hash,
                             "effects" => :list, "order" => :int, "enabled" => :bool, "notes" => :text },
      "skill_trainer" => { "name" => :string, "npcs" => :list, "skills" => :hash, "techniques" => :list, "requires" => :json,
                           "fee" => :hash, "materials" => :list, "order" => :int, "enabled" => :bool, "notes" => :text },
      "skill_policy" => { "ladder" => :id, "max" => :num, "multiplier" => :num, "temporary_progress" => :id,
                          "practice_cooldown" => :num, "practice_daily" => :num, "repeat_window" => :num, "repeat_decay" => :num,
                          "stat_ref" => :num, "temporary_stacking" => :id },
      "rank_ladder" => { "name" => :string, "kind" => :id, "thresholds" => :hash, "start" => :num, "step" => :num,
                         "max_level" => :int, "label" => :string, "enabled" => :bool, "notes" => :text },
      "stat_modifier" => { "name" => :string, "stat" => :id, "target" => :id, "resource" => :id, "op" => :id, "value" => :num, "category" => :id,
                           "stacking" => :id, "priority" => :int, "duration" => :num, "persistence" => :id,
                           "description" => :text, "enabled" => :bool },
      "stacking_policy" => { "mode" => :id, "group_by" => :id, "max_stacks" => :int, "enabled" => :bool },
      "stat_policy" => { "order" => :list, "percent_mode" => :id, "rounding" => :id, "decimals" => :int },
      "rpg_resource" => { "name" => :string, "abbrev" => :string, "description" => :text, "max" => :num, "min" => :num,
                      "limit" => :num, "start" => :string, "decimals" => :int, "color" => :id,
                      "capacity_policy" => :id, "players" => :bool, "npcs" => :bool, "regen" => :id,
                      "thresholds" => :hash, "costs" => :hash, "order" => :int, "enabled" => :bool, "notes" => :text },
      "regen_policy" => { "rate" => :num, "interval" => :num, "amount" => :num, "delay" => :num, "rest" => :hash,
                          "environment" => :hash, "requires" => :list, "offline" => :bool, "offline_factor" => :num,
                          "decay" => :num, "enabled" => :bool, "notes" => :text }
    }.freeze
  end
end
