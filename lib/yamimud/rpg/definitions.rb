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
                           environment admin].freeze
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

    Statistic = Struct.new(:id, :name, :abbrev, :description, :category, :start, :min, :max, :ranks, :decimals,
                           :order, :origin, keyword_init: true) do
      def clamp(v) = v.clamp(min, max)

      def to_h
        { "id" => id, "name" => name, "abbrev" => abbrev, "description" => description, "category" => category,
          "start" => start, "min" => min, "max" => max, "ranks" => ranks, "decimals" => decimals,
          "order" => order, "origin" => origin }
      end
    end

    Category = Struct.new(:id, :name, :description, :order, :origin, keyword_init: true) do
      def to_h = { "id" => id, "name" => name, "description" => description, "order" => order, "origin" => origin }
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

    ModifierDef = Struct.new(:id, :name, :stat, :op, :value, :category, :stacking, :priority, :duration,
                             :persistence, :description, :origin, keyword_init: true) do
      def to_h
        { "id" => id, "name" => name, "stat" => stat, "op" => op, "value" => value, "category" => category,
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
                       "order" => :int, "enabled" => :bool, "notes" => :text },
      "stat_category" => { "name" => :string, "description" => :text, "order" => :int, "enabled" => :bool },
      "rank_ladder" => { "name" => :string, "kind" => :id, "thresholds" => :hash, "start" => :num, "step" => :num,
                         "max_level" => :int, "label" => :string, "enabled" => :bool, "notes" => :text },
      "stat_modifier" => { "name" => :string, "stat" => :id, "op" => :id, "value" => :num, "category" => :id,
                           "stacking" => :id, "priority" => :int, "duration" => :num, "persistence" => :id,
                           "description" => :text, "enabled" => :bool },
      "stacking_policy" => { "mode" => :id, "group_by" => :id, "max_stacks" => :int, "enabled" => :bool },
      "stat_policy" => { "order" => :list, "percent_mode" => :id, "rounding" => :id, "decimals" => :int }
    }.freeze
  end
end
