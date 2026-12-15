# frozen_string_literal: true

module YamiMUD
  module Territory
    # Who belongs to a controller, who may act for it, and how controllers
    # stand with each other (mixed into Territory::System).
    #
    # Controllers are "kind:id":
    #   c:<character id>     that character
    #   faction:<id>         characters whose "faction" (or "factions") property names it, or whose standing
    #                        reaches the policy's member_standing; NPCs of that faction
    #   org:<name>           characters whose "org" (or "orgs") property names it
    #   alliance:<id>        members of any of its members (a territory_alliance)
    #   <kind>:<id>          a pack's territory_membership(:kind) decides
    #
    # Who acts for a controller (claims, transfers, policies): the character
    # itself; for a faction or an organisation, a rank among the policy's
    # officer_ranks; for one territory, the officers its controller
    # delegated; staff.
    #
    # Diplomacy: each controller declares a relation (allied, neutral,
    # hostile) to another, and agreements (passage, trade,
    # resource_sharing, non_aggression). An alliance needs both sides; one
    # side alone makes hostility; an agreement is in force while both sides
    # keep it. Without declarations: co-members of a territory_alliance are
    # allied, factions follow their records' allies and rivals, everyone
    # else is the policy's default_relation.
    module Relations
      def role_of(c)
        return nil unless c.is_a?(Character)

        c.respond_to?(:session) && c.session.respond_to?(:account) && c.session.account&.role ||
          YamiMUD.best_effort("territory: role") { @engine.accounts.find(c.account_name)&.role } || "player"
      end

      def staff?(c) = c.is_a?(Character) && Permissions.rank(role_of(c)) >= Permissions.rank(policy("staff_role"))

      def self_ref(c) = "c:#{c.id}"

      def props_list(c, *keys) = keys.flat_map { |k| Array(c.respond_to?(:[]) ? c[k] : nil) }.map(&:to_s).reject(&:empty?)

      def faction_entry(id) = YamiMUD.best_effort("territory: faction") { @engine.gameplay&.factions&.get(id) }

      # (1.0.0) Faction warfare, when it runs: its factions' members, ranks,
      # diplomacy and agreements count here too (docs/WARFARE.md).
      def warfare
        w = @engine.respond_to?(:warfare) ? @engine.warfare : nil
        w&.active? ? w : nil
      end

      # Whether an actor belongs to a controller.
      def member?(c, ref)
        return false unless c && ref

        kind, id = ref.to_s.split(":", 2)
        case kind
        when "c" then c.respond_to?(:id) && c.id == id
        when "faction"
          if c.is_a?(Character)
            warfare&.member_of?(c, id) || props_list(c, "faction", "factions").include?(id) ||
              (!(min = policy("member_standing")).nil? && c.standing(id).to_f >= min.to_f)
          else
            YamiMUD.best_effort("territory: npc faction") { @engine.gameplay.factions.npc_faction(c) }.to_s == id
          end
        when "org" then c.is_a?(Character) && props_list(c, "org", "orgs").include?(id)
        when "alliance" then alliance_members(id).any? { |m| m != ref && member?(c, m) }
        else
          hook = @defs.hooks[:memberships][kind] or return false
          v = guarded("territory_membership #{kind}") { hook.call(c, id, api) }
          v && v != false ? true : false
        end
      end

      # The rank a character holds in a controller (nil: none known).
      def rank_in(c, ref)
        kind, id = ref.to_s.split(":", 2)
        case kind
        when "faction"
          if (w = warfare) && (f = w.faction(id)) && (m = w.membership(c, f))
            return w.rank_def(f, m["rank"])&.[]("name")
          end
          (e = faction_entry(id)) && @engine.gameplay.factions.rank(e, c.standing(id))
        when "org" then c["org_rank"]&.to_s
        else
          hook = @defs.hooks[:memberships][kind]
          v = hook && guarded("territory_membership #{kind}") { hook.call(c, id, api) }
          v.is_a?(String) ? v : nil
        end
      end

      # The members of an alliance: a territory_alliance's, or one founded
      # by declaration (diplomacy "alliances").
      def alliance_members(id)
        d = @defs.alliance(id)
        return Array(d["members"]) if d

        Array(@global.dig("alliances", id.to_s))
      end

      # Whether c may act for a controller: itself, or an officer of it.
      def acts_for?(c, ref)
        return false unless c.is_a?(Character) && ref

        kind, = ref.to_s.split(":", 2)
        return c.id == ref.to_s.delete_prefix("c:") if kind == "c"
        return alliance_members(ref.to_s.split(":", 2).last).any? { |m| m != ref && acts_for?(c, m) } if kind == "alliance"
        return false unless member?(c, ref)

        rank = rank_in(c, ref) or return false
        officers = Array(policy("officer_ranks")).map(&:to_s)
        officers.include?(rank) || officers.include?("#{ref}:#{rank}")
      end

      # Whether c governs a territory: acts for its controller, is one of
      # its officers, or acts for a territory above it that holds it.
      def authority?(c, h)
        return false unless c.is_a?(Character) && h.controller

        acts_for?(c, h.controller) || Array(h.st["officers"]).include?(c.id)
      end

      # Every controller an actor belongs to (as far as can be listed:
      # itself, its factions and organisations, their alliances).
      def controllers_of(c)
        return [] unless c

        out = []
        out << self_ref(c) if c.is_a?(Character)
        if c.is_a?(Character)
          props_list(c, "faction", "factions").each { |f| out << "faction:#{f}" }
          warfare&.factions_of(c)&.each { |f| out << "faction:#{f}" }
          if (min = policy("member_standing"))
            c.reputation.each { |f, v| out << "faction:#{f}" if v.to_f >= min.to_f } if c.respond_to?(:reputation)
          end
          props_list(c, "org", "orgs").each { |o| out << "org:#{o}" }
        elsif (f = YamiMUD.best_effort("territory: npc faction") { @engine.gameplay.factions.npc_faction(c) })
          out << "faction:#{f}"
        end
        out.uniq!
        alliances = @defs.all(:alliance).values.select { |a| (Array(a["members"]) & out).any? }.map { |a| "alliance:#{a.id}" }
        (@global["alliances"] || {}).each { |id, mem| alliances << "alliance:#{id}" if (Array(mem) & out).any? }
        out + alliances.uniq
      end

      # -- diplomacy ------------------------------------------------------------------------------

      def diplo(a) = (@global["diplomacy"][a.to_s] ||= {})
      def declared(a, b) = @global.dig("diplomacy", a.to_s, b.to_s) || {}

      def shared_alliance?(a, b)
        return true if alliance_members(a.to_s.split(":", 2).last).include?(b.to_s) && a.to_s.start_with?("alliance:")
        return true if alliance_members(b.to_s.split(":", 2).last).include?(a.to_s) && b.to_s.start_with?("alliance:")

        @defs.all(:alliance).each_value.any? { |al| (Array(al["members"]) & [a, b]).size == 2 } ||
          (@global["alliances"] || {}).each_value.any? { |m| (Array(m) & [a, b]).size == 2 }
      end

      # How controller a stands with controller b.
      def relation(a, b)
        return "self" if a && a == b
        return policy("default_relation") unless a && b
        if (w = warfare) && (r = w.territory_relation(a, b))
          return r
        end

        da = declared(a, b)["relation"]
        db = declared(b, a)["relation"]
        return "hostile" if da == "hostile" || db == "hostile"
        return "allied" if da == "allied" && db == "allied"
        return "allied" if shared_alliance?(a, b)

        if a.start_with?("faction:") && b.start_with?("faction:")
          fa = faction_entry(a.delete_prefix("faction:"))
          fid = b.delete_prefix("faction:")
          return "allied" if fa && Array(fa["allies"]).map(&:to_s).include?(fid)
          return "hostile" if fa && Array(fa["rivals"]).map(&:to_s).include?(fid)
        end
        return "neutral" if da || db

        policy("default_relation")
      end

      def agreement?(a, b, kind)
        return true if warfare&.territory_agreement?(a, b, kind)

        t = now
        [declared(a, b), declared(b, a)].all? do |d|
          u = (d["agreements"] || {})[kind.to_s]
          !u.nil? && (u.to_f.zero? || u.to_f > t)
        end
      end

      # How an actor stands with a territory's controller: :member,
      # "allied", "neutral" or "hostile" (hostility wins, then alliance).
      def standing_with(c, h)
        ctrl = h.controller or return "neutral"
        return :member if member?(c, ctrl)

        rels = controllers_of(c).map { |x| relation(x, ctrl) }
        return "hostile" if rels.include?("hostile")
        return "allied" if rels.include?("allied") || rels.include?("self")

        "neutral"
      end

      # Whether an actor's side has an agreement with the controller that
      # opens a topic to it.
      def agreed?(c, h, topic)
        ctrl = h.controller or return false
        kinds = AGREEMENT_TOPICS.select { |_, topics| topics.include?(topic.to_s) }.keys
        return false if kinds.empty?

        controllers_of(c).any? { |x| kinds.any? { |k| agreement?(x, ctrl, k) } }
      end

      # A controller declares its relation to another (relation: allied,
      # neutral, hostile) or an agreement (agreement: kind, hours: nil for
      # open-ended, 0 to end it).
      def declare!(by, h, other, relation: nil, agreement: nil, hours: nil)
        ctrl = h.controller or raise ValidationError, "#{h.name} has no one to speak for it."
        raise ValidationError, "You don't speak for #{h.name}." unless authority?(by, h) || staff?(by)

        other = Territory.controller!(other, "the other side")
        raise ValidationError, "That is #{h.name}'s own controller." if other == ctrl

        d = (diplo(ctrl)[other] ||= {})
        if relation
          raise ValidationError, "Relations: #{RELATIONS.join(', ')}." unless RELATIONS.include?(relation.to_s)

          before = relation(ctrl, other)
          d["relation"] = relation.to_s
          d["t"] = now.round
          after = relation(ctrl, other)
          publish(:territory_relation_changed, territory: h.id, controller: ctrl, other: other, declared: relation.to_s, from: before, to: after, by: by)
        end
        if agreement
          raise ValidationError, "Agreements: #{AGREEMENTS.join(', ')}." unless AGREEMENTS.include?(agreement.to_s)

          ag = (d["agreements"] ||= {})
          if hours && hours.to_f <= 0
            ag.delete(agreement.to_s)
          else
            ag[agreement.to_s] = hours ? (now + (hours.to_f * 3600)).round : 0
          end
          publish(:territory_agreement_changed, territory: h.id, controller: ctrl, other: other, agreement: agreement.to_s,
                                                in_force: agreement?(ctrl, other, agreement), by: by)
        end
        dirty_global!
        audit!({ "t" => now.round, "event" => "diplomacy", "territory" => h.id, "by" => actor_ref(by), "controller" => ctrl, "other" => other,
                 "relation" => relation&.to_s, "agreement" => agreement&.to_s }.compact)
        { "relation" => relation(ctrl, other), "agreements" => AGREEMENTS.select { |k| agreement?(ctrl, other, k) } }
      end

      def actor_ref(by)
        case by
        when Character then "c:#{by.id}"
        when nil then "system"
        else by.to_s
        end
      end
    end
  end
end
