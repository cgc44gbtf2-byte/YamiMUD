# frozen_string_literal: true

module YamiMUD
  # Faction warfare (1.0.0): organisations that players and NPCs belong to,
  # diplomacy between them, formal wars fought over the territories of the
  # territory system, objectives captured and besieged, contribution,
  # supplies, NPC forces, rewards and consequences.
  #
  # It owns no land and no fighting. Who holds a territory is the territory
  # system's (a capture is a Territory#set_controller! with method
  # "conquest"); hitting things is combat's (a gate is damaged by combat
  # damage to its structure, or by siege equipment through `war siege`);
  # money is the economy's (treasuries, costs and rewards are ledger
  # operations with one-time ids); private property stays its owner's when
  # the land around it changes hands.
  #
  # Genre-independent and classless: faction types, diplomatic states, war
  # rules, objectives, rewards, supplies and every formula are data from
  # content packs (Warfare::PackDSL) and builders' records. Without
  # definitions, or with warfare.enabled false, the system is dormant
  # (docs/WARFARE.md).
  module Warfare
    # What a rank may do (a rank with "*" may do everything).
    PERMISSIONS = %w[invite recruit kick promote demote ranks diplomacy declare_war surrender treasury supplies objectives
                     announce headquarters settings dissolve].freeze

    DEFAULT_RANKS = [
      { "id" => "leader", "name" => "Leader", "level" => 100, "permissions" => ["*"] },
      { "id" => "officer", "name" => "Officer", "level" => 50,
        "permissions" => %w[invite recruit kick promote demote announce supplies objectives] },
      { "id" => "member", "name" => "Member", "level" => 10, "permissions" => %w[supplies] },
      { "id" => "recruit", "name" => "Recruit", "level" => 1, "permissions" => [] }
    ].freeze

    # Built-in diplomatic states. relation is what the territory system sees
    # (allied, neutral, hostile); the flags open territory agreements
    # (trade, passage, resource_sharing, non_aggression), let NPCs of the
    # two sides attack each other (npc_attack) and let war rules apply
    # between players (pvp). war: only a war sets it. proposal: both sides
    # must agree (else one side declares it). hours: it lapses into `after`.
    DIPLOMATIC_STATES = {
      "neutral" => { "name" => "Neutral", "relation" => "neutral", "proposal" => false },
      "friendly" => { "name" => "Friendly", "relation" => "neutral", "trade" => true, "passage" => true, "proposal" => true },
      "allied" => { "name" => "Allied", "relation" => "allied", "trade" => true, "passage" => true, "resource_sharing" => true,
                    "non_aggression" => true, "joins_wars" => true, "proposal" => true },
      "rival" => { "name" => "Rival", "relation" => "hostile", "proposal" => false },
      "hostile" => { "name" => "Hostile", "relation" => "hostile", "npc_attack" => true, "proposal" => false },
      "at_war" => { "name" => "At war", "relation" => "hostile", "npc_attack" => true, "pvp" => true, "war" => true },
      "ceasefire" => { "name" => "Ceasefire", "relation" => "neutral", "non_aggression" => true, "proposal" => true,
                       "hours" => 48, "after" => "hostile" },
      "non_aggression" => { "name" => "Non-aggression pact", "relation" => "neutral", "non_aggression" => true, "proposal" => true },
      "vassal" => { "name" => "Vassal", "relation" => "allied", "passage" => true, "trade" => true, "non_aggression" => true,
                    "directed" => true, "joins_wars" => true, "proposal" => true }
    }.freeze
    STATE_FLAGS = %w[trade passage resource_sharing non_aggression npc_attack pvp war proposal directed joins_wars].freeze
    AGREEMENT_FLAGS = %w[trade passage resource_sharing non_aggression].freeze

    OBJECTIVE_KINDS = %w[capture_point control_point command_post flag stronghold fortification supply_depot
                         resource_installation transport_hub strategic_npc gate wall barrier siege_engine custom].freeze
    OBJECTIVE_STATES = %w[neutral contested capturing controlled disabled recovering protected].freeze
    REQUIREMENTS = %w[occupation interaction combat delivery].freeze
    WAR_PHASES = %w[declared preparing active paused ended].freeze
    SIDES = %w[attackers defenders].freeze
    WAR_OUTCOMES = %w[victory defeat surrender peace draw expired cancelled].freeze
    CONTRIBUTIONS = %w[damage defense_damage healing support capture defense delivery repair logistics reinforcement
                       reconnaissance operation kill custom].freeze
    REWARD_TYPES = %w[reputation currency item material title achievement treasury territory_stat resource_access discount
                      supply].freeze
    CONSEQUENCES = %w[territory_loss treasury_penalty occupation stability reparations surrender_terms reputation].freeze

    ID = Gear::ID
    MAX_NAME = 40

    KINDS = {
      faction_type: { record: "war_faction_type", dsl: :war_faction_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "player" => { type: :bool }, "npc" => { type: :bool },
        "max_members" => { type: :int, min: 1, max: 100_000 }, "min_members" => { type: :int, min: 0, max: 10_000 },
        "cost" => { type: :hash }, "requires" => { type: :json }, "ranks" => { type: :json }, "open" => { type: :bool },
        "tags" => { type: :ids }, "order" => { type: :int }
      } },
      faction: { record: "war_faction", dsl: :war_faction, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "type" => { type: :id }, "npc" => { type: :bool },
        "leader" => { type: :string }, "hq" => { type: :ref }, "ranks" => { type: :json }, "open" => { type: :bool },
        "requires" => { type: :json }, "max_members" => { type: :int, min: 1, max: 100_000 }, "color" => { type: :string },
        "protected_hours" => { type: :num, min: 0, max: 87_600 }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      state: { record: "war_diplomacy_state", dsl: :war_diplomacy_state, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "relation" => { type: :choice, in: %w[allied neutral hostile] },
        "trade" => { type: :bool }, "passage" => { type: :bool }, "resource_sharing" => { type: :bool },
        "non_aggression" => { type: :bool }, "npc_attack" => { type: :bool }, "pvp" => { type: :bool }, "proposal" => { type: :bool },
        "directed" => { type: :bool }, "joins_wars" => { type: :bool }, "hours" => { type: :num, min: 0, max: 87_600 },
        "after" => { type: :id }, "order" => { type: :int }
      } },
      relation: { record: "war_relation", dsl: :war_relation, fields: {
        "a" => { type: :id }, "b" => { type: :id }, "state" => { type: :id }
      } },
      rule: { record: "war_rule", dsl: :war_rule, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "declare" => { type: :hash },
        "preparation_hours" => { type: :num, min: 0, max: 8760 }, "schedule" => { type: :json },
        "max_hours" => { type: :num, min: 0.01, max: 87_600 }, "participation" => { type: :hash }, "victory" => { type: :hash },
        "surrender" => { type: :hash }, "pvp" => { type: :hash }, "territories" => { type: :ids }, "objectives" => { type: :ids },
        "rewards" => { type: :hash }, "consequences" => { type: :json }, "contribution" => { type: :hash },
        "capture" => { type: :hash }, "peace" => { type: :hash }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      objective: { record: "war_objective", dsl: :war_objective, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: OBJECTIVE_KINDS },
        "room" => { type: :ref }, "territory" => { type: :id }, "requires" => { type: :ids },
        "capture_seconds" => { type: :num, min: 1, max: 86_400 }, "points" => { type: :num, min: 0, max: 100_000 },
        "value" => { type: :num, min: 0, max: 100_000 }, "durability" => { type: :int, min: 0, max: 10_000_000 },
        "repair" => { type: :hash }, "exit" => { type: :string }, "structure" => { type: :ref }, "garrison" => { type: :hash },
        "npc" => { type: :ref }, "supplies" => { type: :hash }, "depot" => { type: :bool }, "holds_territory" => { type: :bool },
        "cooldown_seconds" => { type: :num, min: 0, max: 604_800 }, "recover_seconds" => { type: :num, min: 0, max: 604_800 },
        "owner" => { type: :id }, "protected" => { type: :bool }, "patrol" => { type: :list }, "tags" => { type: :ids },
        "order" => { type: :int }
      } },
      reward: { record: "war_reward", dsl: :war_reward, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "entries" => { type: :json }
      } },
      supply: { record: "war_supply", dsl: :war_supply, fields: {
        "name" => { type: :string }, "unit" => { type: :string }, "items" => { type: :hash }, "generated" => { type: :hash },
        "max" => { type: :int, min: 1, max: 100_000_000 }
      } },
      policy: { record: "war_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "tick" => { type: :num, min: 1, max: 3600 }, "player_factions" => { type: :bool },
        "creation_cost" => { type: :hash }, "creation_requires" => { type: :json }, "max_members" => { type: :int, min: 1, max: 100_000 },
        "max_factions_per_character" => { type: :int, min: 1, max: 20 }, "invite_hours" => { type: :num, min: 0.01, max: 8760 },
        "proposal_hours" => { type: :num, min: 0.01, max: 8760 }, "protection" => { type: :hash }, "contribution" => { type: :hash },
        "npc" => { type: :hash }, "logistics" => { type: :hash }, "war_pvp" => { type: :bool }, "announce" => { type: :bool },
        "protocol" => { type: :bool }, "staff_role" => { type: :choice, in: Permissions::ROLES },
        "history_size" => { type: :int, min: 0, max: 100_000 }, "audit_size" => { type: :int, min: 0, max: 100_000 },
        "default_rule" => { type: :id }
      } }
    }.freeze

    DEFAULT_PROTECTION = {
      "new_faction_hours" => 24.0, "offline" => true, "safe_flag" => "safe", "min_attackers" => 1, "min_defenders" => 0,
      "imbalance" => true, "capture_cooldown" => 300.0, "declare_cooldown_hours" => 24.0, "max_wars" => 3, "max_size_ratio" => 0.0,
      "protected_territories" => true, "logout_grace" => 60.0
    }.freeze
    DEFAULT_CONTRIBUTION = {
      "weights" => { "damage" => 1.0, "defense_damage" => 1.0, "healing" => 1.2, "support" => 1.0, "capture" => 50.0,
                     "defense" => 25.0, "delivery" => 2.0, "repair" => 1.5, "logistics" => 1.0, "reinforcement" => 5.0,
                     "reconnaissance" => 3.0, "operation" => 20.0, "kill" => 5.0, "custom" => 1.0 },
      "half_life" => 3600.0, "soft_cap" => 200.0, "same_target_seconds" => 120.0, "same_target_max" => 3,
      "min_score" => 10.0, "min_minutes" => 0.0
    }.freeze
    DEFAULT_NPC = { "enabled" => true, "max_units" => 200, "max_per_objective" => 6, "max_moves_per_tick" => 50,
                    "max_patrols" => 40, "retreat_below" => 25.0, "engage" => true }.freeze
    DEFAULT_LOGISTICS = { "enabled" => true, "shortage_factor" => 0.5, "objective_upkeep" => {}, "reinforce_cost" => {},
                          "repair_cost" => {} }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "tick" => 10.0, "player_factions" => true, "creation_cost" => nil, "creation_requires" => nil,
      "max_members" => 200, "max_factions_per_character" => 1, "invite_hours" => 72.0, "proposal_hours" => 48.0,
      "protection" => DEFAULT_PROTECTION, "contribution" => DEFAULT_CONTRIBUTION, "npc" => DEFAULT_NPC,
      "logistics" => DEFAULT_LOGISTICS, "war_pvp" => true, "announce" => true, "protocol" => true, "staff_role" => "admin",
      "history_size" => 200, "audit_size" => 5000, "default_rule" => nil
    }.freeze

    RULE_DEFAULTS = {
      "preparation_hours" => 1.0, "max_hours" => 168.0, "schedule" => "continuous",
      "declare" => { "min_members" => 1, "cooldown_hours" => 24, "from" => %w[neutral rival hostile] },
      "participation" => { "min_attackers" => 0, "min_defenders" => 0, "allies" => true, "max_allies" => 3 },
      "victory" => { "score" => 1000 }, "surrender" => { "allowed" => true, "after_hours" => 0 },
      "pvp" => { "enabled" => true }, "peace" => { "state" => "ceasefire" }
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
        when :ids then :list
        when :list then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v) = Gear.field(name, spec, v)
    def num!(v, what, min: nil, max: nil) = Extraction.num!(v, what, min: min, max: max)
    def keys!(h, allowed, what) = Extraction.keys!(h, allowed, what)

    def id!(v, what)
      s = v.to_s.downcase
      raise ValidationError, "#{what} must be an id (lowercase letters, digits, _)" unless ID.match?(s)

      s
    end

    def name!(v, what = "name")
      s = v.to_s.strip.gsub(/\s+/, " ")
      raise ValidationError, "#{what} must be 2 to #{MAX_NAME} characters" unless s.length.between?(2, MAX_NAME)
      raise ValidationError, "#{what} may use letters, digits, spaces and - ' ." unless s.match?(/\A[\p{L}\p{N}][\p{L}\p{N} '.-]*\z/)

      s
    end

    def ranks!(list, what = "ranks")
      raise ValidationError, "#{what} is a list of {id, name, level, permissions}" unless list.is_a?(Array) && !list.empty?

      seen = {}
      list.map do |r|
        raise ValidationError, "#{what}: each rank is an object" unless r.is_a?(Hash)

        keys!(r, %w[id name level permissions], what)
        id = id!(r["id"], "#{what}.id")
        raise ValidationError, "#{what}: #{id} twice" if seen[id]

        seen[id] = true
        perms = Array(r["permissions"]).map(&:to_s)
        bad = perms - PERMISSIONS - ["*"]
        raise ValidationError, "#{what}.#{id}: unknown permissions #{bad.join(', ')} (#{PERMISSIONS.join(', ')})" unless bad.empty?

        { "id" => id, "name" => (r["name"] || id.tr('_', ' ').capitalize).to_s[0, 30],
          "level" => num!(r["level"] || 1, "#{what}.#{id}.level", min: 0, max: 1000).to_i, "permissions" => perms.uniq }
      end.sort_by { |r| -r["level"] }
    end

    def money!(h, what) = Territory.money!(h, what)
    def materials!(h, what) = Territory.materials!(h, what)

    def check_reward_entries!(list, what)
      raise ValidationError, "#{what} is a list of reward entries" unless list.is_a?(Array)

      list.each_with_index do |e, i|
        w = "#{what}[#{i}]"
        raise ValidationError, "#{w} is an object with a type" unless e.is_a?(Hash) && e["type"]
        raise ValidationError, "#{w}.type: #{REWARD_TYPES.join(', ')}" unless REWARD_TYPES.include?(e["type"].to_s)

        keys!(e, %w[type amount currency item count faction title achievement flag stat territory topic hours percent supply to who rank_min],
              w)
        num!(e["amount"], "#{w}.amount", min: -1_000_000_000, max: 1_000_000_000) if e.key?("amount")
        num!(e["count"], "#{w}.count", min: 1, max: 10_000) if e.key?("count")
        num!(e["percent"], "#{w}.percent", min: 0, max: 100) if e.key?("percent")
        raise ValidationError, "#{w}.item must be a prototype id like area:key" if e["item"] && !YamiMUD::ID.ref?(e["item"].to_s)
        raise ValidationError, "#{w}.who: winners, losers, participants, contributors or top" if e["who"] &&
                                                                                                    !%w[winners losers participants contributors top].include?(e["who"].to_s)
      end
      list
    end

    def check_consequences!(list, what)
      raise ValidationError, "#{what} is a list of consequences" unless list.is_a?(Array)

      list.each_with_index do |c, i|
        w = "#{what}[#{i}]"
        raise ValidationError, "#{w} is an object with a type" unless c.is_a?(Hash) && c["type"]
        raise ValidationError, "#{w}.type: #{CONSEQUENCES.join(', ')}" unless CONSEQUENCES.include?(c["type"].to_s)

        keys!(c, %w[type amount percent stat hours days currency state on to], w)
        num!(c["amount"], "#{w}.amount", min: -1_000_000_000, max: 1_000_000_000) if c.key?("amount")
        num!(c["percent"], "#{w}.percent", min: 0, max: 100) if c.key?("percent")
        raise ValidationError, "#{w}.on: losers or winners" if c["on"] && !%w[losers winners].include?(c["on"].to_s)
      end
      list
    end

    # A schedule: "continuous", or {windows: [{days: [0..6], from: "HH:MM", to: "HH:MM"}], zone: "utc"}.
    def check_schedule!(s, what)
      return s if s.nil? || s == "continuous"
      raise ValidationError, "#{what} is \"continuous\" or {windows: [...]}" unless s.is_a?(Hash) && s["windows"].is_a?(Array)

      s["windows"].each_with_index do |w, i|
        raise ValidationError, "#{what}.windows[#{i}] needs from and to (HH:MM)" unless w.is_a?(Hash) && hhmm?(w["from"]) && hhmm?(w["to"])

        days = Array(w["days"] || (0..6).to_a)
        raise ValidationError, "#{what}.windows[#{i}].days are 0 (Sunday) to 6" unless days.all? { |d| d.is_a?(Integer) && d.between?(0, 6) }
      end
      s
    end

    def hhmm?(v) = v.to_s.match?(/\A([01]\d|2[0-3]):[0-5]\d\z/)

    # Studio record form checks (shape only; references when the draft is built).
    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or raise ValidationError, "#{type}: unknown field #{k}"
        field(k, f, v) unless v.nil?
      end
      # (a record being written in the Studio may not have its room or its
      # sides yet: the registry reports those as problems until it does)
      shape = rec
      shape = rec.merge("room" => "draft:room") if kind == :objective && !rec["room"]
      return rec if kind == :policy || (kind == :relation && !(rec["a"] && rec["b"] && rec["state"]))

      Registry.check_shape!(kind, shape)
      rec
    end
  end
end
