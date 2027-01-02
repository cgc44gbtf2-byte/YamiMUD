# frozen_string_literal: true

module YamiMUD
  # Shops, factions and quests run by the engine from builder records.
  #
  # Everything is generic: money is a counter per currency, reputation a
  # number from -1000 to 1000 per faction, and quests are lists of
  # objectives built from a few primitives (visit a room, talk to an NPC,
  # hold or hand over items, have a flag). There are no statistics, levels
  # or experience; rewards are money, items, reputation and flags. Content
  # packs hook in through events (before_buy, quest_completed, ...) or
  # replace the commands entirely (override: true).
  module Gameplay
    # Parsing and validation of the text forms builders type into records.
    #
    #   objectives  visit:<room>  talk:<npc proto>  collect:<proto>[:n]
    #               deliver:<proto>[:n]  flag:<name>
    #   requires    quest:<quest id>  flag:<name>  faction:<id><op><n>
    #               (op one of >= <= > < =); (1.0.10) any of them negated
    #               with a leading "!" (!quest:<id>: not completed, so a
    #               branch closes once the other one is taken; !flag:<name>);
    #               (1.3.0) or anything docs/CONDITIONS.md describes
    #   rewards     {"coins": 25, "items": ["town:lamp"], "reputation": {"guild": 50},
    #                "flags": ["guild_member"]}
    #   ranks       Name:threshold (faction ranks, e.g. "Friend:200")
    module Rules
      OBJECTIVES = %w[visit talk collect deliver flag kill].freeze
      REQUIREMENTS = %w[quest flag faction].freeze
      MAX_COUNT = 1000
      MAX_REWARD = 1_000_000_000

      Objective = Struct.new(:kind, :ref, :count, :text, keyword_init: true) do
        def key = text
        # Tracked as it happens (visit, talk) rather than checked at the end.
        def event? = %w[visit talk].include?(kind)
        # Counted as it happens: kill:<npc prototype>[:count] (Combat).
        def counted? = kind == "kill"
      end

      # When a quest's branch is chosen: on acceptance (the choice
      # stands even if the quest is abandoned) or on completion (abandoning
      # frees it; meanwhile no other branch can be taken alongside).
      BRANCH_LOCKS = %w[accept complete].freeze

      Requirement = Struct.new(:kind, :ref, :op, :value, :text, :negated, keyword_init: true)

      module_function

      def objective(text)
        text = text.to_s.strip.downcase
        kind, rest = text.split(":", 2)
        raise ValidationError, "objective '#{text}': kinds are #{OBJECTIVES.join(', ')}" unless OBJECTIVES.include?(kind)
        raise ValidationError, "objective '#{text}' needs a target (#{kind}:...)" if rest.to_s.empty?

        case kind
        when "flag"
          raise ValidationError, "objective '#{text}': flag names are identifiers" unless Attributes::ID.match?(rest)

          Objective.new(kind: kind, ref: rest, count: 1, text: text)
        when "visit", "talk"
          raise ValidationError, "objective '#{text}': #{rest} is not an id like area:key" unless ID.ref?(rest)

          Objective.new(kind: kind, ref: rest, count: 1, text: text)
        else
          parts = rest.split(":")
          count = 1
          if parts.size > 2 && parts.last.match?(/\A\d+\z/)
            count = parts.pop.to_i
            raise ValidationError, "objective '#{text}': count must be 1-#{MAX_COUNT}" unless count.between?(1, MAX_COUNT)
          end
          ref = parts.join(":")
          raise ValidationError, "objective '#{text}': #{ref} is not a prototype id like area:key" unless ID.ref?(ref)

          Objective.new(kind: kind, ref: ref, count: count, text: text)
        end
      end

      def requirement(text)
        text = text.to_s.strip.downcase
        return combined(text) if Conditions::Expression.compound?(text.delete_prefix("!")) || !REQUIREMENTS.include?(text[/\A!?([a-z_]+)/, 1])

        if text.start_with?("!")
          req = requirement(text[1..])
          req.negated = true
          req.text = text
          return req
        end
        kind, rest = text.split(":", 2)
        raise ValidationError, "requirement '#{text}': kinds are #{REQUIREMENTS.join(', ')}" unless REQUIREMENTS.include?(kind)
        raise ValidationError, "requirement '#{text}' needs a target" if rest.to_s.empty?

        case kind
        when "faction"
          m = rest.match(/\A([a-z][a-z0-9_]*)\s*(>=|<=|>|<|=)\s*(-?\d+)\z/) or
            raise ValidationError, "requirement '#{text}': write faction:<id>>=<number>"
          Requirement.new(kind: kind, ref: m[1], op: m[2], value: m[3].to_i, text: text)
        when "flag"
          raise ValidationError, "requirement '#{text}': flag names are identifiers" unless Attributes::ID.match?(rest)

          Requirement.new(kind: kind, ref: rest, text: text)
        else
          raise ValidationError, "requirement '#{text}': #{rest} is not a quest id" unless Attributes::ID.match?(rest) || ID.ref?(rest)

          Requirement.new(kind: kind, ref: rest, text: text)
        end
      end

      # A condition of any other kind, or several together.
      def combined(text)
        Requirement.new(kind: "when", ref: Conditions.compile(text), text: text)
      rescue ValidationError => e
        raise ValidationError, "requirement '#{text}': #{e.message}"
      end

      # [name, threshold] pairs sorted by threshold.
      def ranks(list)
        Array(list).map do |entry|
          name, threshold = entry.to_s.split(":", 2).map(&:strip)
          value = Integer(threshold.to_s, exception: false)
          raise ValidationError, "rank '#{entry}': write Name:threshold (e.g. Friend:200)" if name.to_s.empty? || value.nil?

          [name[0, 40], value.clamp(-Character::REPUTATION_LIMIT, Character::REPUTATION_LIMIT)]
        end.sort_by(&:last)
      end

      def check_rewards(h)
        h.each do |k, v|
          case k
          when "items"
            bad = Array(v).reject { |r| ID.ref?(r.to_s) }
            raise ValidationError, "rewards items must be prototype ids: #{bad.join(', ')}" unless v.is_a?(Array) && bad.empty?
            raise ValidationError, "at most 20 reward items" if v.size > 20
          when "reputation"
            raise ValidationError, "rewards reputation is {\"faction\": amount}" unless v.is_a?(Hash)

            v.each do |f, n|
              raise ValidationError, "reputation #{f}: faction ids are identifiers" unless Attributes::ID.match?(f.to_s)
              raise ValidationError, "reputation #{f}: a whole number" unless n.is_a?(Integer) && n.abs <= Character::REPUTATION_LIMIT * 2
            end
          when "flags"
            bad = Array(v).reject { |f| Attributes::ID.match?(f.to_s) }
            raise ValidationError, "rewards flags must be identifiers: #{bad.join(', ')}" unless v.is_a?(Array) && bad.empty?
          else
            raise ValidationError, "rewards: '#{k}' is not a currency id" unless Attributes::ID.match?(k.to_s)
            raise ValidationError, "rewards #{k}: a whole number 0-#{MAX_REWARD}" unless v.is_a?(Integer) && v.between?(0, MAX_REWARD)
          end
        end
      end

      # Semantic checks of whole records (called by Records.check).
      def check_record(type, rec)
        case type
        when "quest"
          Array(rec["objectives"]).each { |o| objective(o) }
          Array(rec["requires"]).each { |r| requirement(r) }
          check_rewards(rec["rewards"]) if rec["rewards"]
          if rec["branch_lock"] && !BRANCH_LOCKS.include?(rec["branch_lock"].to_s)
            raise ValidationError, "branch_lock is #{BRANCH_LOCKS.join(' or ')}"
          end
          raise ValidationError, "branch_lock needs a branch" if rec["branch_lock"] && !rec["branch"]
        when "faction"
          ranks(rec["ranks"]) if rec["ranks"]
          Array(rec["allies"]).each { |a| raise ValidationError, "allies are faction ids" unless Attributes::ID.match?(a) }
          Array(rec["rivals"]).each { |a| raise ValidationError, "rivals are faction ids" unless Attributes::ID.match?(a) }
        when "dialogue" then Dialogue.check!(rec)
        when "condition" then Conditions.check!(rec["when"]) if rec["when"]
        when "trigger"
          raise ValidationError, "on: there is no event '#{rec['on']}' (#{Triggers::Events::LIST.keys.join(', ')})" if rec["on"] && !Triggers::Events.known?(rec["on"])
          %w[if require].each { |k| Conditions.check!(rec[k]) if rec[k] }
        when "timer"
          Conditions.check!(rec["if"]) if rec["if"]
        when "shop"
          %w[markup markdown].each do |k|
            raise ValidationError, "#{k} is a factor from 0 to 100 (e.g. 1.25)" if rec[k] && !rec[k].to_f.between?(0, 100)
          end
          (rec["stock"] || {}).each do |ref, n|
            raise ValidationError, "stock maps prototype ids to counts, e.g. {\"town:bread\": 10}" unless ID.ref?(ref.to_s) && n.is_a?(Integer) && n.between?(0, 100_000)
          end
          raise ValidationError, "elasticity is 0-2" if rec["elasticity"] && !rec["elasticity"].to_f.between?(0, 2)
          %w[wallet budget max_stock restock_amount].each do |k|
            raise ValidationError, "#{k} must not be negative" if rec[k] && rec[k].to_i.negative?
          end
          raise ValidationError, "restock_every is at least 1 second" if rec["restock_every"] && rec["restock_every"].to_f < 1
          if rec["hours"] && !rec["hours"].match?(/\A\d{1,2}-\d{1,2}\z|\A[a-z_]+\z/)
            raise ValidationError, "hours is a range like 8-18 or a day phase like day"
          end
        end
        rec
      end
    end
  end
end
