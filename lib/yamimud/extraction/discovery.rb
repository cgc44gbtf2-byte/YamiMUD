# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Finding deposits and judging them (mixed into Extraction::System).
    # Docs: docs/EXTRACTION.md#discovery.
    #
    # A deposit is visible (everyone sees it), hidden (found by surveying
    # or prospecting, or the methods its discovery names) or concealed
    # (found only by the methods, tools, flags, maps or people its
    # discovery names). What a character found is theirs (Person#known):
    # private, shared with their party ('resources share'), or given by an
    # NPC, a map or research (api.extraction.reveal, items with "reveals").
    #
    # discovery: {"difficulty": 30, "methods": ["prospecting", "tracking"],
    #             "tools": ["dowsing_rod"], "flags": ["mineral_sense"],
    #             "requires": {...conditions}, "message": "..."}
    #   methods   activity ids (or modes: survey, prospect) that can find it
    #   tools     carrying a tool with one of these tags shows it at once
    #   flags     having one of these flags (a detection ability) shows it at once
    module Discovery
      def known?(c, dep) = person(c).knows?(dep.id)

      # Whether a character can see (and so work) a deposit.
      def perceives?(c, dep)
        return true unless dep.hidden?
        return true if known?(c, dep) || staff?(c)

        if detects?(c, dep)
          reveal(c, dep, by: "detection", quiet: true)
          return true
        end
        false
      end

      # A detection ability (flag) or a detecting tool shows it at once.
      def detects?(c, dep)
        disc = dep["discovery"] || {}
        return true if Array(disc["flags"]).any? { |f| c.flag?(f.to_s) }

        tags = Array(disc["tools"]).map(&:to_s)
        !tags.empty? && tools_carried(c).any? { |_, info| (Array(info["tags"]) & tags).any? }
      end

      def visible_deposits(c, room = c.room)
        deposits_in(room).select { |d| perceives?(c, d) && !d.exhausted? }
      end

      # Records that a character knows a deposit. by: how (survey,
      # prospect, detection, party, npc, map, research, staff...).
      def reveal(c, dep, by:, quiet: false, estimate: nil)
        pr = person(c)
        fresh = !pr.knows?(dep.id)
        entry = (pr.known[dep.id] ||= {})
        entry["t"] = now.round
        entry["by"] = by.to_s if fresh || entry["by"].nil?
        entry["est"] = estimate if estimate
        dirty_person!(pr)
        return false unless fresh

        publish(:deposit_discovered, character: c, deposit: dep.id, by: by.to_s, scope: "private")
        unless quiet
          msg = dep.dig_discovery("message") || "You discover #{dep.name}."
          c.send_text("{yellow}#{msg}{x}") if c.respond_to?(:send_text)
        end
        protocol_dirty(c)
        true
      end

      def forget(c, dep)
        pr = person(c)
        return false unless pr.known.delete(dep.id)

        dirty_person!(pr)
        true
      end

      # Shares what a character knows of a deposit with their party.
      def share(c, dep)
        raise ValidationError, "You don't know of that deposit." unless known?(c, dep) || !dep.hidden?
        raise ValidationError, "Discoveries are private in this world." if policy("share") == "private"

        parties = @engine.parties
        party = parties.respond_to?(:party_of) && parties.party_of(c)
        raise ValidationError, "You are not in a party." unless party

        told = []
        party.members.each_key do |mid|
          next if mid == c.id

          who = world.find(mid) || mid
          told << mid if reveal(who, dep, by: "party:#{c.name}", quiet: !who.respond_to?(:send_text))
          who.send_text("#{c.name} shares the whereabouts of #{dep.name}.") if who.respond_to?(:send_text)
        end
        publish(:deposit_shared, character: c, deposit: dep.id, scope: "party", with: told)
        told.size
      end

      # A map, a report or research notes (an item whose prototype has
      # "reveals" data): what it tells of.
      def study(c, item)
        r = item.proto_id && world.prototype(item.proto_id)&.data&.[]("reveals")
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} tells you nothing of deposits." unless r.is_a?(Hash)

        found = []
        all_deps.each do |dep|
          hit = Array(r["deposits"]).include?(dep.id) || Array(r["types"]).include?(dep["type"].to_s) ||
                (dep.area_key || dep.shard).then { |k| Array(r["areas"]).include?(k) }
          found << dep if hit && !dep.exhausted? && reveal(c, dep, by: "map", quiet: true)
        end
        publish(:deposits_studied, character: c, item: item, deposits: found.map(&:id))
        found
      end

      # Every deposit defined (not object deposits, which are where they are).
      def all_deps = @deps.values

      # -- estimates ----------------------------------------------------------------------------

      WORDS = [[0.85, "plentiful"], [0.6, "ample"], [0.35, "modest"], [0.15, "scarce"], [0.0, "nearly worked out"]].freeze

      def amount_word(frac)
        return "worked out" if frac <= 0

        WORDS.find { |min, _| frac >= min }&.last || "nearly worked out"
      end

      def estimate_skill(c)
        stat = policy("estimate_skill")
        stat ? stat_value(c, stat) : 0.0
      end

      # [low, high] of what is left, as a character judges it: the better
      # their skill (policy estimate_skill), the narrower; exact from 100.
      def estimate(c, dep, bonus: 0.0)
        settle(dep)
        q = dep.remaining
        skill = estimate_skill(c) + bonus
        err = policy("estimate_error").to_f * [(1.0 - (skill / 100.0)), 0.0].max
        return [q.floor, q.floor] if err <= 0.0001

        # (the same judgement each time, so asking again doesn't narrow it)
        seed = [c.respond_to?(:id) ? c.id : c.to_s, dep.id, (q / [dep.capacity, 1].max * 20).floor].hash
        off = Random.new(seed).rand(-err..err)
        # (a window of width 2*err around a point within err of the truth: it always holds the truth)
        hi = [(q * (1 + off + err)).ceil, dep.capacity.ceil].min
        [[[(q * (1 + off - err)).floor, 0].max, hi].min, hi]
      end

      # -- surveying and prospecting -------------------------------------------------------------

      def methods_for(dep)
        list = Array(dep.dig_discovery("methods")).map(&:to_s)
        return list unless list.empty?

        dep.visibility == "hidden" ? %w[survey prospect] : []
      end

      # Tries to find hidden deposits here by a method (an activity). Returns
      # the deposits found.
      def discover(c, act, skill:, bonus: 0.0)
        found = []
        deposits_in(c.room).each do |dep|
          next unless dep.hidden? && !known?(c, dep) && !dep.exhausted?
          next unless (methods_for(dep) & [act.id, act["mode"].to_s]).any?

          disc = dep["discovery"] || {}
          next if disc["requires"] && !Gear::Conditions.met?(@engine, c, disc["requires"])

          chance = (0.5 + ((skill + bonus - disc["difficulty"].to_f) / 100.0)).clamp(0.05, 0.95)
          chance *= 0.5 if act["mode"] == "survey" && dep.visibility == "hidden" # (prospecting looks harder)
          found << dep if rng.rand < chance && reveal(c, dep, by: act.id)
        end
        found
      end
    end
  end
end
