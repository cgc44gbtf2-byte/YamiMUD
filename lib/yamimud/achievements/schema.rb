# frozen_string_literal: true

module YamiMUD
  # Achievements, titles, records and leaderboards (1.0.0).
  #
  #   records       numbers the engine keeps for a character, their account
  #                 and (where asked) their faction: lifetime, this week,
  #                 this month, this season, and by region
  #   achievements  goals met by records, statistics, other achievements,
  #                 conditions or staff review; rewards given exactly once
  #   titles        names worn with a character's own (prefix, suffix,
  #                 standalone); no mechanical effect unless one is defined
  #   leaderboards  cached, paginated rankings of records, statistics,
  #                 wealth, equipment, companions, factions and more
  #   hall of fame  world-firsts, unique feats, records held and once held,
  #                 season standings, legacies of characters who are gone
  #
  # It owns no fighting, money or land: it listens to the engine's events
  # (Tracking), and pays rewards through the systems that own them.
  # Genre-independent and classless: every category, record, achievement,
  # title, leaderboard and season is data from content packs
  # (Achievements::PackDSL) and builders' records. Without definitions, or
  # with achievements.enabled false, the system is dormant
  # (docs/ACHIEVEMENTS.md).
  module Achievements
    SCOPES = %w[character account].freeze
    SUBJECTS = %w[character account faction].freeze
    PERIODS = %w[lifetime weekly monthly season].freeze
    AGGREGATES = %w[sum max last].freeze
    ANNOUNCE = %w[none self room world].freeze
    VISIBILITY = %w[public hidden secret].freeze

    # What a title is: an office someone holds, an honour given, a trade, a
    # name earned with a group, what a character's own (natural) strength
    # has earned, a feat, or something from an event.
    TITLE_KINDS = %w[rank honorary profession reputation strength feat event].freeze
    TITLE_POSITIONS = %w[prefix suffix standalone].freeze

    # What the hall of fame remembers.
    HALL_KINDS = %w[first unique record season legacy feat].freeze

    # The main key of one criterion (the rest qualify it: min, period, kind, region...).
    CRITERIA = %w[record stat achievements points requires hook title faction_rank].freeze
    CRITERION_KEYS = (CRITERIA + %w[min period kind region name faction any]).freeze

    # What a leaderboard ranks.
    #   record        a record's value (with the board's period and region)
    #   stat          a statistic, natural or effective (kind:)
    #   achievements  "points" or "count"
    #   wealth        money held, in a currency (true: the default one)
    #   equipment     what is worn, by the equipment system's own score
    #   companions    "level" (the highest), "count"
    #   faction       "members", "treasury", "territories", "structures" (subject: faction)
    #   territories   territories held
    #   structures    structures standing
    #   hook          a pack's leaderboard_source
    BOARD_SOURCES = %w[record stat achievements wealth equipment companions faction territories structures hook].freeze

    REWARD_KEYS = %w[titles currency items reputation flags stats recipes companions cosmetics unlocks hooks].freeze

    ID = Gear::ID
    MAX_CRITERIA = 12

    KINDS = {
      category: { record: "achievement_category", dsl: :achievement_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "order" => { type: :int }
      } },
      record_category: { record: "record_category", dsl: :record_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "order" => { type: :int }
      } },
      record: { record: "record_stat", dsl: :record_stat, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id }, "unit" => { type: :string },
        "aggregate" => { type: :choice, in: AGGREGATES }, "source" => { type: :id }, "track" => { type: :json },
        "events" => { type: :ids }, "regional" => { type: :bool }, "faction" => { type: :bool },
        "visibility" => { type: :choice, in: %w[public private hidden] }, "cooldown" => { type: :num, min: 0, max: 31_536_000 },
        "max_per_hour" => { type: :num, min: 0, max: 1_000_000_000 }, "order" => { type: :int }
      } },
      achievement: { record: "achievement", dsl: :achievement, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "points" => { type: :int, min: 0, max: 100_000 }, "hidden" => { type: :bool }, "secret" => { type: :bool },
        "repeatable" => { type: :hash }, "unique" => { type: :bool }, "first" => { type: :bool },
        "scope" => { type: :choice, in: SCOPES }, "season" => { type: :id }, "criteria" => { type: :json }, "any" => { type: :bool },
        "requires" => { type: :ids }, "review" => { type: :bool }, "manual" => { type: :bool }, "rewards" => { type: :hash },
        "announce" => { type: :choice, in: ANNOUNCE }, "hall" => { type: :bool }, "text" => { type: :text },
        "tags" => { type: :ids }, "order" => { type: :int }
      } },
      title: { record: "title", dsl: :title, fields: {
        "name" => { type: :string }, "text" => { type: :string }, "description" => { type: :text },
        "position" => { type: :choice, in: TITLE_POSITIONS }, "format" => { type: :string },
        "kind" => { type: :choice, in: TITLE_KINDS }, "rarity" => { type: :id }, "color" => { type: :id },
        "visibility" => { type: :choice, in: VISIBILITY }, "requires" => { type: :json }, "auto" => { type: :bool },
        "lapse" => { type: :bool }, "duration" => { type: :num, min: 1, max: 3_153_600_000 }, "exclusive" => { type: :bool },
        "transferable" => { type: :bool }, "permanent" => { type: :bool }, "scope" => { type: :choice, in: SCOPES },
        "staff" => { type: :bool }, "effects" => { type: :json }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      leaderboard: { record: "leaderboard", dsl: :leaderboard, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id }, "source" => { type: :hash },
        "subject" => { type: :choice, in: SUBJECTS }, "period" => { type: :choice, in: PERIODS }, "region" => { type: :id },
        "sort" => { type: :choice, in: %w[desc asc] }, "size" => { type: :int, min: 1, max: 10_000 },
        "minimum" => { type: :num, min: -1_000_000_000_000, max: 1_000_000_000_000 },
        "min_participants" => { type: :int, min: 0, max: 100_000 }, "ties" => { type: :choice, in: %w[shared earliest] },
        "refresh" => { type: :num, min: 0, max: 86_400 }, "hall" => { type: :bool }, "include_staff" => { type: :bool },
        "visibility" => { type: :choice, in: %w[public staff] }, "unit" => { type: :string }, "order" => { type: :int }
      } },
      season: { record: "ranking_season", dsl: :ranking_season, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "starts" => { type: :string }, "ends" => { type: :string },
        "order" => { type: :int }
      } },
      policy: { record: "achievement_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "tick" => { type: :num, min: 1, max: 3600 },
        "staff_role" => { type: :choice, in: Permissions::ROLES }, "exclude_roles" => { type: :list }, "exclude_flags" => { type: :list },
        "page_size" => { type: :int, min: 3, max: 100 }, "board_size" => { type: :int, min: 1, max: 10_000 },
        "board_refresh" => { type: :num, min: 0, max: 86_400 }, "max_board_entries" => { type: :int, min: 10, max: 1_000_000 },
        "sample_per_tick" => { type: :int, min: 1, max: 10_000 }, "repeat_window" => { type: :num, min: 0, max: 31_536_000 },
        "social_cooldown" => { type: :num, min: 0, max: 86_400 }, "max_unique" => { type: :int, min: 10, max: 1_000_000 },
        "announce" => { type: :choice, in: ANNOUNCE }, "rarities" => { type: :hash }, "hall_size" => { type: :int, min: 0, max: 100_000 },
        "season_top" => { type: :int, min: 0, max: 100 }, "audit_size" => { type: :int, min: 0, max: 100_000 },
        "protocol" => { type: :bool }, "who_titles" => { type: :bool }, "look_titles" => { type: :bool }, "income_types" => { type: :list }, "spend_types" => { type: :list },
        "title_effects" => { type: :bool }, "legacy_records" => { type: :int, min: 0, max: 50 },
        "reward_retries" => { type: :int, min: 1, max: 100 }, "retry_delay" => { type: :num, min: 1, max: 86_400 }, "account_label" => { type: :string }
      } }
    }.freeze

    DEFAULT_RARITIES = { "common" => "white", "uncommon" => "green", "rare" => "cyan", "epic" => "magenta", "legendary" => "yellow" }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "tick" => 30.0, "staff_role" => "admin", "exclude_roles" => %w[builder admin owner],
      "exclude_flags" => %w[test_character], "page_size" => 10, "board_size" => 100, "board_refresh" => 30.0,
      "max_board_entries" => 5000, "sample_per_tick" => 25, "repeat_window" => 3600.0, "social_cooldown" => 60.0,
      "max_unique" => 20_000, "announce" => "self", "rarities" => DEFAULT_RARITIES, "hall_size" => 2000, "season_top" => 3,
      "audit_size" => 5000, "protocol" => true, "who_titles" => true, "look_titles" => true,
      "income_types" => %w[issue wage loot interest payment commission freight], "spend_types" => %w[payment fee tax bank_fee freight],
      "title_effects" => true, "legacy_records" => 8, "reward_retries" => 5, "retry_delay" => 60.0, "account_label" => "%{name}'s household"
    }.freeze

    DEFAULTS = {
      record: { "aggregate" => "sum", "visibility" => "public" },
      achievement: { "points" => 0, "scope" => "character" },
      title: { "position" => "suffix", "kind" => "honorary", "visibility" => "public", "scope" => "character" },
      leaderboard: { "subject" => "character", "period" => "lifetime", "sort" => "desc", "ties" => "shared" }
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
        when :ids, :list then :list
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v) = Gear.field(name, spec, v)

    def id!(v, what)
      s = v.to_s.downcase
      raise ValidationError, "#{what} must be an id (lowercase letters, digits, _)" unless ID.match?(s)

      s
    end

    # criteria: a list of hashes, each with one main key (CRITERIA) and its
    # qualifiers. A single hash is a list of one.
    def criteria!(list, what = "criteria")
      list = [list] if list.is_a?(Hash)
      raise ValidationError, "#{what} is a list of {record:|stat:|achievements:|points:|requires:|hook:|title:|faction_rank:, min: ...}" unless list.is_a?(Array)
      raise ValidationError, "#{what}: at most #{MAX_CRITERIA}" if list.size > MAX_CRITERIA

      list.map do |c|
        raise ValidationError, "#{what}: each is a hash" unless c.is_a?(Hash)

        c = c.transform_keys(&:to_s)
        main = c.keys & CRITERIA
        raise ValidationError, "#{what}: each needs exactly one of #{CRITERIA.join(', ')} (got #{c.keys.join(', ')})" unless main.size == 1
        bad = c.keys - CRITERION_KEYS
        raise ValidationError, "#{what}: unknown key #{bad.join(', ')}" unless bad.empty?
        raise ValidationError, "#{what}: min must be a number" if c.key?("min") && !c["min"].is_a?(Numeric)
        raise ValidationError, "#{what}: period is #{PERIODS.join(', ')}" if c["period"] && !PERIODS.include?(c["period"].to_s)
        raise ValidationError, "#{what}: kind is natural or effective" if c["kind"] && !%w[natural effective].include?(c["kind"].to_s)

        case main.first
        when "record", "stat", "hook", "title" then c[main.first] = c[main.first].to_s
        when "achievements" then c["achievements"] = Array(c["achievements"]).map(&:to_s)
        when "points" then raise ValidationError, "#{what}: points is a number" unless c["points"].is_a?(Numeric)
        when "requires" then raise ValidationError, "#{what}: requires is a condition hash" unless c["requires"].is_a?(Hash)
        when "faction_rank"
          c["faction_rank"] = c["faction_rank"].is_a?(Numeric) ? c["faction_rank"] : c["faction_rank"].to_s
        end
        c["period"] = c["period"].to_s if c["period"]
        c["kind"] = c["kind"].to_s if c["kind"]
        c
      end
    end

    # track: [{event:, who:, amount:, where: {...}, unique:, region:}]
    TRACK_KEYS = %w[event who amount where unique region].freeze
    def track!(list)
      list = [list] if list.is_a?(Hash)
      raise ValidationError, "track is a list of {event:, who:, amount:, where:, unique:}" unless list.is_a?(Array) && list.all?(Hash)

      list.map do |t|
        t = t.transform_keys(&:to_s)
        bad = t.keys - TRACK_KEYS
        raise ValidationError, "track: unknown key #{bad.join(', ')}" unless bad.empty?
        raise ValidationError, "track: each needs an event" if t["event"].to_s.empty?
        raise ValidationError, "track: where is a hash" if t["where"] && !t["where"].is_a?(Hash)

        t["event"] = t["event"].to_s
        %w[who unique region].each { |k| t[k] = t[k].to_s if t[k] }
        t["amount"] = t["amount"].to_s if t["amount"] && !t["amount"].is_a?(Numeric)
        t
      end
    end

    def rewards!(h)
      raise ValidationError, "rewards is a hash of #{REWARD_KEYS.join(', ')}" unless h.is_a?(Hash)

      h = h.transform_keys(&:to_s)
      bad = h.keys - REWARD_KEYS
      raise ValidationError, "rewards: unknown #{bad.join(', ')} (#{REWARD_KEYS.join(', ')})" unless bad.empty?

      %w[titles flags recipes companions cosmetics unlocks hooks].each { |k| h[k] = Array(h[k]).map(&:to_s) if h.key?(k) }
      if h.key?("items")
        h["items"] = Array(h["items"]).map do |i|
          i = { "item" => i.to_s } unless i.is_a?(Hash)
          i = i.transform_keys(&:to_s)
          raise ValidationError, "rewards.items: #{i['item']} must be a prototype id like area:key" unless YamiMUD::ID.ref?(i["item"].to_s)

          { "item" => i["item"].to_s, "count" => (i["count"] || 1).to_i.clamp(1, 1000) }
        end
      end
      %w[currency reputation stats].each do |k|
        next unless h.key?(k)
        raise ValidationError, "rewards.#{k} is {id: amount}" unless h[k].is_a?(Hash) && h[k].values.all?(Numeric)

        h[k] = h[k].transform_keys(&:to_s)
      end
      raise ValidationError, "rewards.currency amounts are positive whole numbers" if h["currency"]&.values&.any? { |n| n.to_i != n || n <= 0 }

      h
    end

    def effects!(list)
      raise ValidationError, "effects is a list of modifiers ({stat:, op:, value:})" unless list.is_a?(Array) && list.all?(Hash)

      list.map do |m|
        m = m.transform_keys(&:to_s)
        raise ValidationError, "effects: each needs a stat and a value" unless m["stat"] && m["value"].is_a?(Numeric)

        m
      end
    end

    def date!(v, what)
      Time.utc(*v.to_s.split(/[-T: ]/).first(5).map { |x| Integer(x, 10) }).to_f
    rescue StandardError
      raise ValidationError, "#{what} is a date like 2027-03-01 (UTC)"
    end

    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or raise ValidationError, "#{type}: unknown field #{k}"
        field(k, f, v) unless v.nil?
      end
      Registry.check_shape!(kind, rec) unless kind == :policy
      rec
    end
  end
end
