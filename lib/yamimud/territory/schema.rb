# frozen_string_literal: true

module YamiMUD
  # Territorial claims and sovereignty (1.0.0): who governs which part of
  # the world, and what that allows. A territory is a set of rooms (named
  # rooms, whole areas, whole geography zones, or rooms claimed one by one)
  # of a territory type; types have a jurisdictional level, so territories
  # nest (a kingdom > a province > a settlement > a district) and never
  # overlap at the same level. A territory has a controller (a character,
  # a faction, an organisation, an alliance, or any kind a pack defines),
  # a state (unclaimed, pending, claimed, protected, contested, occupied,
  # disputed, abandoned, restricted), statistics, policies, a treasury,
  # upkeep and a history.
  #
  # Sovereignty is not property: owning a building, a vehicle or a deposit
  # is decided by those systems; a territory decides what may be done in
  # its rooms. Precedence is fixed: the world's own rules and restrictions,
  # then the outermost territory, then each nested one, then (later)
  # property; an inner territory can only restrict further.
  #
  # Genre-independent and classless: every type, requirement, policy and
  # rule is data from content packs (Territory::PackDSL) and builders'
  # records. Without definitions the system is dormant (docs/TERRITORY.md).
  module Territory
    STATES = %w[unclaimed pending claimed protected contested occupied disputed abandoned restricted].freeze

    # Valid state changes (anything else needs staff and force).
    TRANSITIONS = {
      "unclaimed" => %w[pending claimed protected restricted],
      "pending" => %w[claimed unclaimed contested],
      "claimed" => %w[contested disputed occupied abandoned unclaimed protected restricted],
      "protected" => %w[unclaimed claimed restricted],
      "contested" => %w[claimed occupied disputed unclaimed],
      "occupied" => %w[claimed contested disputed unclaimed],
      "disputed" => %w[claimed contested unclaimed],
      "abandoned" => %w[unclaimed pending claimed],
      "restricted" => %w[unclaimed claimed protected]
    }.freeze

    # States in which a controller governs (its policies apply).
    HELD = %w[claimed contested occupied disputed].freeze
    # States whose definition's own policies apply without a controller.
    GOVERNED = (HELD + %w[protected restricted]).freeze
    # States from which a territory can be claimed.
    OPEN = %w[unclaimed abandoned].freeze

    # What a policy governs. Systems that exist ask the territory system
    # themselves (movement, extraction, combat, shops, vehicles); later
    # ones (construction, property, parking) call Territory::System#permit.
    TOPICS = %w[entry passage extraction machines hunting harvesting construction trade vehicles parking combat pvp
                abilities mounts pets claims].freeze

    METHODS = %w[unoccupied purchase marker quest contract grant transfer admin conquest].freeze
    # Methods a player chooses (the `territory claim` command); quests and
    # contracts are awarded by the game (Claims#check_method!).
    PLAYER_METHODS = %w[unoccupied purchase marker].freeze
    AWARD_METHODS = %w[quest contract].freeze
    STATS = %w[influence control stability security prosperity population importance].freeze
    RELATIONS = %w[allied neutral hostile].freeze
    AGREEMENTS = %w[passage trade resource_sharing non_aggression].freeze

    # Agreements that open topics to the other side's members.
    AGREEMENT_TOPICS = {
      "passage" => %w[entry passage mounts pets vehicles], "trade" => %w[trade parking],
      "resource_sharing" => %w[extraction machines hunting harvesting], "non_aggression" => []
    }.freeze

    BUILTIN_CONTROLLERS = %w[c faction org alliance].freeze
    CONTROLLER = /\A[a-z]{1,16}:[A-Za-z0-9_.:=-]{1,80}\z/
    RULE_WORDS = %w[public members allies controller none].freeze
    RULE_KEYS = %w[default allow deny fee royalty tax treasury exempt quota reserved message].freeze
    UPKEEP_KEYS = %w[amount currency every grace influence activity markers resources rule to failures].freeze
    FAILURE_KEYS = %w[influence stability control suspend_after abandon_after].freeze
    STAT_RULE_KEYS = %w[on stat amount rule].freeze

    KINDS = {
      type: { record: "territory_type", dsl: :territory_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "level" => { type: :int, min: 0, max: 50 },
        "claimable" => { type: :bool }, "foundable" => { type: :bool }, "parents" => { type: :ids },
        "contiguous" => { type: :bool }, "max_rooms" => { type: :int, min: 1, max: 1_000_000 },
        "requires" => { type: :json }, "cost" => { type: :hash }, "materials" => { type: :hash },
        "markers" => { type: :refs }, "min_members" => { type: :int, min: 0, max: 10_000 }, "adjacent" => { type: :bool },
        "limit" => { type: :int, min: 0, max: 100_000 }, "establish" => { type: :num, min: 0, max: 31_536_000 },
        "price" => { type: :num, min: 0, max: 1_000_000_000 }, "expand_cost" => { type: :hash },
        "upkeep" => { type: :hash }, "stats" => { type: :hash }, "policies" => { type: :hash },
        "rules" => { type: :list }, "controllers" => { type: :ids }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      territory: { record: "territory", dsl: :territory, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "type" => { type: :id }, "parent" => { type: :id },
        "rooms" => { type: :rooms }, "areas" => { type: :keys }, "zones" => { type: :keys }, "seat" => { type: :ref },
        "controller" => { type: :controller }, "state" => { type: :choice, in: STATES }, "protected" => { type: :bool },
        "price" => { type: :num, min: 0, max: 1_000_000_000 }, "treasury" => { type: :id },
        "policies" => { type: :hash }, "stats" => { type: :hash }, "upkeep" => { type: :hash }, "requires" => { type: :json },
        "cost" => { type: :hash }, "rules" => { type: :list }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      alliance: { record: "territory_alliance", dsl: :territory_alliance, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "members" => { type: :controllers }
      } },
      policy: { record: "territory_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "sweep" => { type: :num, min: 5, max: 86_400 },
        "member_standing" => { type: :num, min: -1000, max: 1000 }, "officer_ranks" => { type: :list },
        "defaults" => { type: :hash }, "activity_topics" => { type: :hash }, "ability_categories" => { type: :ids },
        "staff_role" => { type: :choice, in: Permissions::ROLES }, "staff_bypass" => { type: :bool },
        "history_size" => { type: :int, min: 0, max: 10_000 }, "audit_size" => { type: :int, min: 0, max: 100_000 },
        "downtime_upkeep" => { type: :bool }, "max_catchup" => { type: :int, min: 1, max: 1000 },
        "stat_max" => { type: :num, min: 1, max: 1_000_000 }, "default_relation" => { type: :choice, in: RELATIONS },
        "offer_hours" => { type: :num, min: 0.01, max: 8760 }, "permit_hours" => { type: :num, min: 0.01, max: 87_600 },
        "show_in_room" => { type: :bool }, "announce" => { type: :bool }, "protocol" => { type: :bool },
        "quota_window" => { type: :num, min: 60, max: 31_536_000 }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "sweep" => 60.0, "member_standing" => nil, "officer_ranks" => [],
      "defaults" => { "claims" => "members" }, "activity_topics" => {}, "ability_categories" => nil, "staff_role" => "admin",
      "staff_bypass" => true, "history_size" => 200, "audit_size" => 5000, "downtime_upkeep" => false, "max_catchup" => 3,
      "stat_max" => 100.0, "default_relation" => "neutral", "offer_hours" => 24.0, "permit_hours" => 24.0,
      "show_in_room" => true, "announce" => true, "protocol" => true, "quota_window" => 86_400.0
    }.freeze

    TYPE_DEFAULTS = {
      "level" => 1, "claimable" => true, "foundable" => false, "contiguous" => false, "min_members" => 0, "adjacent" => false,
      "establish" => 0.0
    }.freeze

    DEFAULT_STATS = { "influence" => 50.0, "control" => 50.0, "stability" => 50.0, "security" => 50.0, "prosperity" => 50.0,
                      "population" => 0.0, "importance" => 0.0 }.freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice, :controller then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids, :refs, :rooms, :keys, :controllers then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v)
      case spec[:type]
      when :json then Gear.json_value(v, name)
      when :rooms
        list = v.is_a?(Array) ? v : v.to_s.split(/[\s,]+/)
        raise ValidationError, "#{name}: at most 20000 rooms (use areas or zones)" if list.size > 20_000

        list.map do |r|
          s = r.to_s.downcase
          raise ValidationError, "#{name}: #{r} is not a room id like area:key" unless YamiMUD::ID.ref?(s)

          s
        end.uniq
      when :keys
        list = v.is_a?(Array) ? v : v.to_s.split(/[\s,]+/)
        list.map do |k|
          s = k.to_s
          raise ValidationError, "#{name}: #{k} is not a key" unless s.match?(/\A[a-z0-9_-]{1,60}\z/)

          s
        end.uniq.first(1000)
      when :controller then controller!(v, name)
      when :controllers then Array(v).map { |x| controller!(x, name) }.uniq.first(500)
      else Gear.field(name, spec, v)
      end
    end

    def controller!(v, what = "controller")
      s = v.to_s
      raise ValidationError, "#{what} is kind:id (c:<character id>, faction:<id>, org:<name>, alliance:<id>)" unless CONTROLLER.match?(s)

      s
    end

    def num!(v, what, min: nil, max: nil) = Extraction.num!(v, what, min: min, max: max)
    def keys!(h, allowed, what) = Extraction.keys!(h, allowed, what)

    def money!(h, what)
      keys!(h, %w[amount currency to], what)
      num!(h["amount"], "#{what}.amount", min: 0, max: 1_000_000_000)
      raise ValidationError, "#{what}.currency must be an id" if h["currency"] && !Gear::ID.match?(h["currency"].to_s)

      h
    end

    def materials!(h, what)
      raise ValidationError, "#{what} is {prototype: count}" unless h.is_a?(Hash)

      h.each do |ref, n|
        raise ValidationError, "#{what}: #{ref} must be a prototype id like area:key" unless YamiMUD::ID.ref?(ref.to_s)

        num!(n, "#{what}.#{ref}", min: 1, max: 100_000)
      end
      h
    end

    # A policy rule: a word (public, members, allies, controller, none) or
    # {default: allow|deny, allow: [subjects], deny: [subjects], fee:,
    #  royalty:, tax:, treasury:, exempt: [subjects], quota:, reserved:, message:}.
    def check_rule!(rule, what)
      return rule if rule.is_a?(String) && RULE_WORDS.include?(rule)
      raise ValidationError, "#{what} is #{RULE_WORDS.join(', ')} or an object" unless rule.is_a?(Hash)

      keys!(rule, RULE_KEYS, what)
      raise ValidationError, "#{what}.default: allow or deny" if rule["default"] && !%w[allow deny].include?(rule["default"].to_s)

      %w[allow deny exempt].each do |k|
        next unless rule.key?(k)
        raise ValidationError, "#{what}.#{k} must be a list of subjects" unless rule[k].is_a?(Array) && rule[k].all? { |s| s.is_a?(String) }

        rule[k].each { |s| check_subject!(s, "#{what}.#{k}") }
      end
      money!(rule["fee"], "#{what}.fee") if rule["fee"]
      if (r = rule["royalty"])
        keys!(r, %w[amount currency], "#{what}.royalty")
        num!(r["amount"], "#{what}.royalty.amount", min: 0, max: 1_000_000)
      end
      raise ValidationError, "#{what}.tax is a tax policy id" if rule["tax"] && !Gear::ID.match?(rule["tax"].to_s)
      raise ValidationError, "#{what}.treasury is an id" if rule["treasury"] && !Gear::ID.match?(rule["treasury"].to_s)

      num!(rule["quota"], "#{what}.quota", min: 0, max: 1_000_000) if rule.key?("quota")
      raise ValidationError, "#{what}.reserved is a list of deposit ids" if rule.key?("reserved") && !rule["reserved"].is_a?(Array)

      rule
    end

    SUBJECT_WORDS = %w[public everyone controller members allies neutral hostile permit officers].freeze

    def check_subject!(s, what)
      return s if SUBJECT_WORDS.include?(s)

      kind, rest = s.split(":", 2)
      raise ValidationError, "#{what}: #{s} is not a subject (#{SUBJECT_WORDS.join(', ')}, or kind:value)" if rest.to_s.empty? || !kind.match?(/\A[a-z]{1,16}\z/)

      s
    end

    def check_policies!(h, what)
      raise ValidationError, "#{what} is {topic: rule}" unless h.is_a?(Hash)

      h.each do |topic, rule|
        raise ValidationError, "#{what}: unknown topic #{topic} (#{TOPICS.join(', ')})" unless TOPICS.include?(topic.to_s)

        check_rule!(rule, "#{what}.#{topic}")
      end
      h
    end

    def check_stats!(h, what)
      raise ValidationError, "#{what} is {statistic: value}" unless h.is_a?(Hash)

      h.each do |k, v|
        raise ValidationError, "#{what}: #{k} is not an id" unless Gear::ID.match?(k.to_s)

        num!(v, "#{what}.#{k}", min: -1_000_000, max: 1_000_000)
      end
      h
    end

    def check_upkeep!(u, what)
      keys!(u, UPKEEP_KEYS, what)
      num!(u["amount"], "#{what}.amount", min: 0, max: 1_000_000_000) if u.key?("amount")
      num!(u["every"], "#{what}.every", min: 0.01, max: 87_600) if u.key?("every")
      num!(u["grace"], "#{what}.grace", min: 0, max: 87_600) if u.key?("grace")
      num!(u["influence"], "#{what}.influence", min: 0, max: 1_000_000) if u.key?("influence")
      num!(u["activity"], "#{what}.activity", min: 0.01, max: 87_600) if u.key?("activity")
      if u.key?("markers") && !(u["markers"].is_a?(Array) && u["markers"].all? { |m| YamiMUD::ID.ref?(m.to_s) })
        raise ValidationError, "#{what}.markers is a list of prototype ids"
      end
      materials!(u["resources"], "#{what}.resources") if u.key?("resources")
      raise ValidationError, "#{what}.to is a treasury id" if u["to"] && !Gear::ID.match?(u["to"].to_s)

      if (f = u["failures"])
        keys!(f, FAILURE_KEYS, "#{what}.failures")
        f.each { |k, v| num!(v, "#{what}.failures.#{k}", min: -1_000_000, max: 1_000_000) }
      end
      u
    end

    def check_rules!(list, what)
      raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)

      list.each_with_index do |r, i|
        w = "#{what}[#{i}]"
        keys!(r, STAT_RULE_KEYS, w)
        raise ValidationError, "#{w} needs on (an event name)" unless r["on"].to_s.match?(/\A[a-z][a-z0-9_]{0,60}\z/)
        raise ValidationError, "#{w} needs a stat and an amount, or a rule" unless (r["stat"] && r.key?("amount")) || r["rule"]

        num!(r["amount"], "#{w}.amount", min: -1_000_000, max: 1_000_000) if r.key?("amount")
      end
      list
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
  end
end
