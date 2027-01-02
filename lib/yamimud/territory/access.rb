# frozen_string_literal: true

module YamiMUD
  module Territory
    WORDS = {
      "public" => { "default" => "allow" }, "members" => { "default" => "deny", "allow" => ["members"] },
      "allies" => { "default" => "deny", "allow" => %w[members allies] },
      "controller" => { "default" => "deny" }, "none" => { "default" => "deny" }
    }.freeze

    DENIED = {
      "entry" => "%s does not allow you in.", "passage" => "You may not go that way through %s.",
      "extraction" => "%s does not allow you to take resources here.", "machines" => "%s does not allow machines to work here.",
      "hunting" => "%s does not allow hunting here.", "harvesting" => "%s does not allow harvesting here.",
      "construction" => "%s does not allow building here.", "trade" => "%s does not allow you to trade here.",
      "vehicles" => "%s does not allow your vehicle in.", "parking" => "%s does not allow you to leave that here.",
      "combat" => "%s does not allow fighting here.", "pvp" => "%s does not allow fighting other players here.",
      "abilities" => "%s does not allow that here.", "mounts" => "%s does not allow mounts in.",
      "pets" => "%s does not allow companions in.", "claims" => "%s does not allow you to claim land within it."
    }.freeze

    # Policies: what a territory allows, and to whom (mixed into
    # Territory::System). Docs: docs/TERRITORY.md#policies.
    #
    # Precedence, always in this order, and nothing later undoes an earlier
    # "no":
    #   1. the world: a room's no_<topic> flag or restriction, or a rule
    #      "<topic>": false on its area or zone (and every system's own
    #      world checks: safe rooms, no_extraction...);
    #   2. each territory the room is in, outermost first (a kingdom, then
    #      its province, then the settlement): each may only restrict;
    #   3. (later) property.
    # Staff pass 2 when the policy's staff_bypass is on, never 1.
    #
    # A territory's rule for a topic is its holder's (set with `territory
    # policy`), else its definition's, else its type's, else the policy's
    # defaults, else public. A territory that is not governed (unclaimed,
    # pending, abandoned, or with its upkeep suspended) applies none.
    #
    # Within a rule: those who act for the controller always may; then
    # anyone a "deny" subject names may not; then anyone an "allow" subject
    # names may; then the default.
    module Access
      def normalize_rule(rule)
        case rule
        when String, Symbol then WORDS[rule.to_s] || WORDS["public"]
        when Hash then rule
        else WORDS["public"]
        end
      end

      # The rule a territory applies to a topic (a Hash).
      def rule_for(h, topic)
        t = topic.to_s
        r = (h.st["policies"] || {})[t]
        r = h.defn&.[]("policies")&.[](t) if r.nil?
        r = h.type&.[]("policies")&.[](t) if r.nil?
        r = (policy("defaults") || {})[t] if r.nil?
        normalize_rule(r.nil? ? "public" : r)
      end

      # Whether a subject names an actor, at a territory, for a topic.
      def subject?(c, h, s, topic)
        case s
        when "public", "everyone" then true
        when "controller" then h.controller && acts_for?(c, h.controller)
        when "officers" then Array(h.st["officers"]).include?(c.respond_to?(:id) ? c.id : nil)
        when "members" then h.controller ? member?(c, h.controller) : false
        when "allies" then %w[allied].include?(standing_with(c, h)) || agreed?(c, h, topic)
        when "neutral" then standing_with(c, h) == "neutral"
        when "hostile" then standing_with(c, h) == "hostile"
        when "permit" then permit_for?(c, h, topic)
        else
          kind, rest = s.split(":", 2)
          case kind
          when "name" then c.respond_to?(:name) && c.name.to_s.casecmp?(rest)
          when "flag" then c.respond_to?(:flag?) && c.flag?(rest)
          when "role" then Permissions.rank(role_of(c)) >= Permissions.rank(rest)
          when "license" then licensed?(c, rest)
          when "prop"
            k, v = rest.split("=", 2)
            c.respond_to?(:[]) && c[k].to_s == v.to_s
          when "standing", "reputation"
            f, min = rest.split(":", 2)
            c.respond_to?(:standing) && c.standing(f).to_f >= min.to_f
          when "condition"
            hook = @defs.hooks[:conditions][rest] or
              return @engine.conditions.find(rest, near: c.respond_to?(:room) ? c.room : nil) ? @engine.conditions.met?("condition:#{rest}", actor: c) : false
            v = guarded("territory_condition #{rest}") { hook.call(c, h, topic.to_s, api) }
            v == true
          when "faction"
            fid, rank = rest.split(":", 2)
            return false unless member?(c, "faction:#{fid}")
            return true unless rank

            at_least_rank?(c, fid, rank)
          else member?(c, s)
          end
        end
      end

      def at_least_rank?(c, fid, rank)
        e = faction_entry(fid) or return false
        ranks = YamiMUD.best_effort("territory: ranks") { Gameplay::Rules.ranks(e["ranks"]) } || []
        want = ranks.find { |n, _| n.to_s.casecmp?(rank) } or return false
        c.standing(fid).to_f >= want[1].to_f
      end

      def licensed?(c, ref)
        return c.respond_to?(:flag?) && c.flag?(ref) unless ref.include?(":")

        c.respond_to?(:items) && c.items.any? { |i| i.proto_id == ref }
      end

      def permit_for?(c, h, topic)
        return false unless c.respond_to?(:id)

        p = (h.st["permits"] || {})[c.id] or return false
        t = now
        [topic.to_s, "all"].any? { |k| (u = p[k]) && (u.to_f.zero? || u.to_f > t) }
      end

      # :allow or :deny for one territory's rule (nil rule: its own).
      def decide(c, h, topic, rule = nil)
        rule ||= rule_for(h, topic)
        return :allow if authority?(c, h)
        return :deny if Array(rule["deny"]).any? { |s| subject?(c, h, s, topic) }
        return :allow if Array(rule["allow"]).any? { |s| subject?(c, h, s, topic) }

        rule["default"].to_s == "deny" ? :deny : :allow
      end

      # Why the world itself forbids a topic in a room (nil: it doesn't).
      def world_refusal(room, topic)
        return nil unless room

        t = topic.to_s
        return "That isn't allowed here." if world.restricted?(room, "no_#{t}")
        return "That isn't allowed here." if world.rules(room)[t] == false

        nil
      end

      def bypass?(c) = policy("staff_bypass") && staff?(c)

      # Whether an actor may do something (a topic) in a room: [ok, why,
      # territory]. Characters, and actors acting for one, are checked;
      # other NPCs are the world's, not a territory's (target: a second
      # party, for systems that need one).
      def permit(c, topic, room, quiet: false, world_rules: true)
        return [true, nil, nil] unless active? && room

        if world_rules && (why = world_refusal(room, topic))
          return [false, why, nil]
        end
        return [true, nil, nil] if bypass?(c)

        at(room).each do |h|
          next unless h.governing?
          next unless decide(c, h, topic) == :deny

          rule = rule_for(h, topic)
          why = rule["message"] || format(DENIED[topic.to_s] || "%s does not allow that.", h.name)
          publish(:territory_permission_denied, territory: h.id, actor: c, topic: topic.to_s, room: room.id) unless quiet
          return [false, why, h]
        end
        [true, nil, nil]
      end

      def permit?(c, topic, room) = permit(c, topic, room, quiet: true)[0]

      # What an actor may do in a room, topic by topic (for `territory
      # permissions` and the Studio): {topic => [ok, why]}.
      def permissions_at(c, room)
        TOPICS.to_h do |t|
          ok, why, = permit(c, t, room, quiet: true)
          [t, [ok, why]]
        end
      end

      # Whether a fee or tax in a rule is waived for an actor (its exempt
      # subjects; by default, members and those who act for the controller).
      def exempt?(c, h, rule, topic)
        return true if authority?(c, h)

        list = rule.key?("exempt") ? Array(rule["exempt"]) : ["members"]
        list.any? { |s| subject?(c, h, s, topic) }
      end

      # -- permits ---------------------------------------------------------------------------------

      # The controller (or staff) lets a character do a topic (or "all")
      # for some hours.
      # (force: a system grant, such as a war reward: no authority asked)
      def grant_permit!(by, h, who, topic = "all", hours: nil, force: false)
        raise ValidationError, "You don't govern #{h.name}." unless force || authority?(by, h) || staff?(by)

        topic = topic.to_s
        raise ValidationError, "Topics: all, #{TOPICS.join(', ')}." unless topic == "all" || TOPICS.include?(topic)

        hrs = (hours || policy("permit_hours")).to_f
        raise ValidationError, "A permit lasts more than no time and at most ten years (hours)." if hrs <= 0 || hrs > 87_600

        id = who.respond_to?(:id) ? who.id : who.to_s
        ((h.st["permits"] ||= {})[id] ||= {})[topic] = (now + (hrs * 3600)).round
        history!(h, "permit", by: actor_ref(by), to: "c:#{id}", topic: topic, hours: hrs.round(2))
        dirty!(h)
        publish(:territory_permission_granted, territory: h.id, character: id, topic: topic, hours: hrs, by: by)
        h.st["permits"][id][topic]
      end

      def revoke_permit!(by, h, who, topic = nil)
        raise ValidationError, "You don't govern #{h.name}." unless authority?(by, h) || staff?(by)

        id = who.respond_to?(:id) ? who.id : who.to_s
        p = (h.st["permits"] || {})[id] or raise ValidationError, "They have no permit in #{h.name}."
        topic ? p.delete(topic.to_s) : p.clear
        h.st["permits"].delete(id) if p.empty?
        history!(h, "revoke", by: actor_ref(by), to: "c:#{id}", topic: topic&.to_s)
        dirty!(h)
        publish(:territory_permission_revoked, territory: h.id, character: id, topic: topic&.to_s, by: by)
        true
      end

      def prune_permits!(h)
        p = h.st["permits"] or return false
        t = now
        changed = false
        p.each_value do |topics|
          topics.reject! { |_, u| !u.to_f.zero? && u.to_f <= t } && (changed = true)
        end
        p.reject! { |_, topics| topics.empty? } && (changed = true)
        changed
      end

      # -- policy changes ----------------------------------------------------------------------------

      def set_policy!(by, h, topic, rule)
        raise ValidationError, "You don't govern #{h.name}." unless authority?(by, h) || staff?(by)

        topic = topic.to_s
        raise ValidationError, "Topics: #{TOPICS.join(', ')}." unless TOPICS.include?(topic)

        pol = (h.st["policies"] ||= {})
        before = pol[topic]
        if rule.nil? || rule.to_s == "default"
          pol.delete(topic)
        else
          rule = Gear.json_value(rule, "policy") unless rule.is_a?(String)
          Territory.check_rule!(rule, topic)
          check_rule_refs!(rule, topic)
          pol[topic] = rule
        end
        history!(h, "policy", by: actor_ref(by), topic: topic, rule: pol[topic] || "default")
        dirty!(h)
        publish(:territory_policy_changed, territory: h.id, topic: topic, from: before, to: pol[topic], by: by)
        rule_for(h, topic)
      end

      def check_rule_refs!(rule, topic)
        return unless rule.is_a?(Hash)

        if (t = rule["tax"]) && !YamiMUD.best_effort("territory: tax") { @engine.economy.defs.tax(t) }
          raise ValidationError, "#{topic}.tax: no tax policy #{t}"
        end
        (Array(rule["allow"]) + Array(rule["deny"]) + Array(rule["exempt"])).each do |s|
          next unless s.start_with?("condition:")
          raise ValidationError, "#{topic}: no territory_condition #{s.delete_prefix('condition:')}" unless @defs.hooks[:conditions].key?(s.delete_prefix("condition:"))
        end
      end
    end
  end
end
