# frozen_string_literal: true

module YamiMUD
  module RPG
    # The skills service (1.0.0, docs/SKILLS.md), mixed into RPG::Library:
    # what an entity knows and can use, learning, experience, ranks,
    # techniques, passive modifiers, temporary access and its sources,
    # trainers, instructors, books, training equipment and practice from
    # the engine's own events. Every change goes through the library's
    # transactions (one at a time, undone together, operation ids), and
    # anything paid goes through the economy's units.
    module SkillService
      PASSIVE = "skill" # (modifier category, sources "skill:<id>")
      TEMP_PREFIX = "sksrc:"
      RECENT = 256
      # The acquisition method each kind of practice counts as.
      PRACTICE_METHOD = { "combat_hit" => "combat", "combat_defense" => "combat", "craft" => "crafting", "extract" => "gathering",
                          "harvest" => "gathering", "treat" => "practice", "explore" => "exploration", "technique" => "practice",
                          "custom" => "practice" }.freeze

      def skills? = enabled? && !@defs.skills.empty?
      def skill_policy(key) = @defs.skill_policy[key.to_s]

      def skill!(id)
        st = @defs.skill(id.to_s) || @defs.find_skill(id) or raise ValidationError, "There is no skill #{id}."
        st
      end

      def technique!(id)
        @defs.technique(id.to_s) || @defs.find_technique(id) or raise ValidationError, "There is no #{id} to learn."
      end

      # -- reading -----------------------------------------------------------------------------

      def learned_skill?(e, id) = !!block(e)&.skill_learned?(id.to_s)
      def skill_access?(e, id) = !!block(e)&.skill_access?(id.to_s)
      def has_skill?(e, id) = skill_access?(e, id)

      def skill_ids(e)
        b = block(e) or return []
        @defs.skills.keys.select { |id| b.skill_access?(id) }
      end

      # Where an entity's access to a skill comes from: "permanent" (learned)
      # and every source granting it now ("item:<id>", "set:<id>", a pack's).
      def skill_sources(e, id)
        b = block(e) or return []
        id = id.to_s
        out = []
        out << "permanent" if b.skill_learned?(id)
        b.skill_temp.each { |src, h| out << src if h.key?(id) }
        t = now
        b.skill_state["tg"].each { |src, g| out << src if g["s"].key?(id) && (g["u"].nil? || g["u"] > t) }
        out
      end

      def skill_value(e, id, kind = :effective)
        b = block(e) or return nil
        b.skill_access?(id.to_s) ? b.value(id.to_s, kind) : nil
      end

      # The cap of a skill: its own, else its statistic's maximum.
      def skill_cap(st) = [(st.skill["cap"] || st.max).to_f, st.max].min

      # A threshold (value or rank name) as a value.
      def skill_at(st, at)
        return at.to_f if at.is_a?(Numeric)

        # (1.0.37: asked thousands of times for a list of techniques)
        ranks = @defs.ladder_for(st)&.ranks
        kept = (@rank_values ||= {}.compare_by_identity)
        kept.clear if kept.size > 32 # (definitions reloaded)
        known = (kept[ranks] ||= {})
        known.fetch(at) do
          r = ranks&.find { |n, _| n.casecmp?(at.to_s) }
          known[at] = r ? r[1].to_f : at.to_s[/\d+/].to_f
        end
      end

      # {"value", "natural", "rank", "rank_index", "floor", "next_at", "cap", "percent", "progress"}
      def skill_level(e, id)
        st = skill!(id)
        v = skill_value(e, st.id) || 0.0
        n = skill_value(e, st.id, :natural) || 0.0
        ladder = @defs.ladder_for(st)
        r = ladder&.rank_of(v)
        cap = skill_cap(st)
        { "value" => v, "natural" => n, "rank" => r&.name, "rank_index" => r ? r.index + 1 : 0, "floor" => r&.floor,
          "next_at" => r&.next_at, "cap" => cap, "percent" => cap.positive? ? (100.0 * v / cap).clamp(0, 100).round(1) : 0.0,
          "ranks" => ladder ? ladder.size : 0 }
      end

      def skill_mastered?(e, id)
        st = skill!(id)
        at = st.skill["mastery"]
        v = skill_value(e, st.id, :natural) || 0.0
        return v >= skill_at(st, at) if at # (1.0.37: a rank's name was read as 0, and everyone had mastered everything)

        ladder = @defs.ladder_for(st)
        return v >= skill_cap(st) unless ladder&.ranks

        v >= ladder.ranks.last[1]
      end

      # -- requirements ------------------------------------------------------------------------

      # What stops an entity learning a skill (or using a method): [] when nothing.
      def skill_problems(e, id, via: nil)
        st = skill!(id)
        h = st.skill
        out = []
        out << "#{st.name} can't be learned that way." if via && !via_allowed?(st, via)
        (h["prereqs"] || {}).each do |sid, min|
          ps = @defs.skill(sid)
          have = skill_value(e, sid, :natural)
          out << "#{ps ? ps.name : sid} #{num(min)} first (you have #{have ? num(have) : 'none'})." if have.nil? || have < min.to_f
        end
        (h["stats"] || {}).each do |sid, min|
          s2 = @defs.stat(sid)
          have = value(e, sid).to_f
          out << "#{s2 ? s2.name : sid} #{num(min)} (you have #{num(have)})." if have < min.to_f
        end
        if h["requires"]
          ok, why = Gear::Conditions.check(@engine, e, h["requires"])
          out << "You need #{why}." unless ok
        end
        if (g = h["exclusive"])
          other = skill_ids_learned(e).find { |x| x != st.id && @defs.skill(x)&.skill&.[]("exclusive") == g }
          out << "#{st.name} can't be learned beside #{@defs.skill(other).name}." if other
        end
        out
      end

      def skill_ids_learned(e) = (block(e)&.skill_state&.[]("s") || {}).keys

      def via_allowed?(st, via)
        return true if %w[admin script].include?(via.to_s)

        list = st.skill["methods"] || skill_policy("methods")
        Array(list).include?(via.to_s)
      end

      # -- learning ----------------------------------------------------------------------------

      # Learns a skill (permanently). force: true skips requirements (staff,
      # scripts). start: its first proficiency. Returns true when learned now.
      def learn_skill(e, id, via: "script", by: nil, start: nil, force: false, op: nil)
        st = skill!(id)
        return false if learned_skill?(e, st.id)

        unless force
          problems = skill_problems(e, st.id, via: via)
          raise ValidationError, problems.first unless problems.empty?
        end
        ensure_stats(e)
        first = (start || st.skill["start"] || 0).to_f
        transaction(e, by: by, reason: :skill_learned, op_id: op) do |tx|
          tx.skill_touch(st.id)
          tx.block.sk_change! { |s| s["s"][st.id] = { "at" => now.round, "via" => via.to_s } }
          cur = tx.block.natural(st.id).to_f
          tx.progress(st.id, [first - cur, 0].max) if first > cur
        end
        @engine.events.publish(:skill_learned, entity: e, skill: st.id, via: via.to_s)
        @engine.events.publish(:specialization_learned, entity: e, skill: st.id, parent: st.skill["parent"]) if st.skill["specialization"]
        tell(e, "{bgreen}You have learned #{st.name}.{x}", progress: true)
        after_skill_change(e, st)
        true
      rescue ResourceService::DuplicateOperation
        false
      end

      # Awards experience: the skill's and policy's multipliers, its
      # statistics' scaling, the packs' rules; never beyond its cap. An
      # entity with only temporary access gains as the policy says (none,
      # accumulate, learn). Returns what was gained.
      # limit: no further than this value (a trainer's or instructor's own).
      def award_skill_xp(e, id, amount, source: "script", op: nil, practice: false, limit: nil)
        st = skill!(id)
        b = block(e) or return 0.0
        learned = b.skill_learned?(st.id)
        unless learned
          tp = (st.skill["temporary_progress"] || skill_policy("temporary_progress")).to_s
          temp = b.skill_temp_access?(st.id)
          # (a skill begun by use is begun only by one's own use: while it is
          # lent, the temporary-progress policy decides, never auto-learning)
          auto = !temp && st.skill["auto"] && skill_problems(e, st.id, via: practice ? "practice" : nil).empty?
          if auto || (temp && tp == "learn")
            learn_skill(e, st.id, via: practice ? "practice" : source.to_s, force: true)
            learned = true
          elsif !(temp && tp == "accumulate")
            return 0.0 # (temporary access gives no lasting proficiency unless the policy says so)
          end
        end
        gain = amount.to_f * (st.skill["multiplier"] || 1).to_f * skill_policy("multiplier").to_f * scaling_factor(e, st)
        (@defs.hooks[:skill_progression] || []).each do |hook|
          r = guarded("skill_progression_rule") { hook.call(e, st.id, gain, source.to_s, api) }
          return 0.0 if r == false

          gain = r.to_f if r.is_a?(Numeric)
        end
        cur = b.natural(st.id).to_f
        gain = [[gain, [skill_cap(st), limit || Float::INFINITY].min - cur].min, 0].max
        return 0.0 unless gain.positive?

        before = skill_level_raw(st, cur)
        transaction(e, reason: :skill_experience, op_id: op) { |tx| tx.progress(st.id, gain) }
        after = skill_level_raw(st, cur + gain)
        ev = @engine.events
        ev.publish(:skill_experience_gained, entity: e, skill: st.id, amount: gain, value: cur + gain, source: source.to_s)
        if after[:index] > before[:index]
          ev.publish(:skill_rank_advanced, entity: e, skill: st.id, rank: after[:name], index: after[:index], value: cur + gain)
          tell(e, "{bgreen}#{st.name}: #{after[:label]}.{x}", progress: true)
        end
        milestones(e, st, cur, cur + gain)
        after_skill_change(e, st) if learned
        # A share of a branch's gains goes to its parent (never the other way).
        if (share = st.skill["parent_share"]) && (par = st.skill["parent"]) && learned_skill?(e, par)
          award_skill_xp(e, par, gain * share.to_f, source: "branch:#{st.id}")
        end
        gain
      rescue ResourceService::DuplicateOperation
        0.0
      end

      def skill_level_raw(st, v)
        r = @defs.ladder_for(st)&.rank_of(v)
        { index: r ? r.index + 1 : 0, name: r&.name, label: r ? "Rank #{Gear::Ascension.roman(r.index + 1)} - #{r.name}" : num(v) }
      end

      def scaling_factor(e, st)
        sc = st.skill["scaling"] or return 1.0
        ref = skill_policy("stat_ref").to_f
        ref = 100.0 unless ref.positive?
        1.0 + sc.sum { |sid, w| w.to_f * (value(e, sid).to_f / ref) }
      end

      def milestones(e, st, from, to)
        Array(st.skill["milestones"]).each do |m|
          at = skill_at(st, m["at"])
          next unless from < at && to >= at

          tell(e, "{bmagenta}#{m['message'] || "#{st.name}: #{m['name'] || 'a milestone'}."}{x}", progress: true)
          @engine.events.publish(:skill_mastery_achieved, entity: e, skill: st.id, milestone: m["name"], value: to)
        end
        mastery = st.skill["mastery"] ? skill_at(st, st.skill["mastery"]) : nil
        return unless mastery && from < mastery && to >= mastery && Array(st.skill["milestones"]).none? { |m| skill_at(st, m["at"]) == mastery }

        @engine.events.publish(:skill_mastery_achieved, entity: e, skill: st.id, milestone: "mastery", value: to)
      end

      # After a skill's value or access changed: techniques learned
      # automatically, passives.
      def after_skill_change(e, st = nil)
        auto_techniques(e) if techniques_may_open?(e, st)
        refresh_skill_passives(e)
        @changed_skills&.[]=(e, true) if e.is_a?(Character)
      end

      # (1.0.37) Going through every technique at every point of practice was
      # a quarter of a fight's work. A skill's gain can open one only when it
      # passes a value some technique asks for; what else techniques ask for
      # (statistics, standing) is still looked at every few seconds.
      SCAN_EVERY = 5.0

      def techniques_may_open?(e, st)
        b = block(e) or return false
        last = b.instance_variable_get(:@tech_scan) || b.instance_variable_set(:@tech_scan, { at: nil, steps: {} })
        if st.nil?
          last[:at] = nil
          last[:steps].clear
          return true
        end
        v = skill_value(e, st.id).to_f
        step = technique_steps(st).count { |x| v + 1e-9 >= x }
        due = last[:at].nil? || last[:steps][st.id] != step || (now - last[:at]).abs >= SCAN_EVERY
        last[:steps][st.id] = step
        last[:at] = now if due
        due
      end

      # The values of a skill at which any technique may open.
      def technique_steps(st)
        @technique_steps = {} if @technique_steps_of != @defs.object_id
        @technique_steps_of = @defs.object_id
        @technique_steps[st.id] ||= @defs.techniques.values.flat_map do |t|
          [t.skills[st.id], *t.any_skills.map { |alt| alt[st.id] }].compact.map { |at| skill_at(st, at) }
        end.uniq.sort
      end

      # -- techniques ----------------------------------------------------------------------------

      def technique_known?(e, tid) = !!block(e)&.skill_state&.dig("k", tid.to_s)

      # [status, reasons]: :learned, :access (usable now without learning:
      # equipment mode), :available (may be learned now), :locked.
      # :lent (usable while access lent by equipment, a transformation or a
      # grant lasts, never learned from it), :available (may be learned now:
      # its skills are met by what the entity has learned), :locked.
      def technique_status(e, tid)
        t = technique!(tid)
        known = technique_known?(e, t.id)
        # learn_requires is for learning: a learned technique never asks it again
        return [:learned, technique_problems(e, t, learning: false) + technique_use_problems(e, t)] if known

        why = technique_problems(e, t)
        return [:locked, why] unless why.empty?
        return [:access, []] if t.mode == "equipment"
        return [:lent, technique_problems(e, t, learned_only: true)] unless technique_problems(e, t, learned_only: true).empty?

        [:available, []]
      end

      # A skill's value as requirements see it. learned_only: what was
      # learned (its natural value), never what lent access or temporary
      # modifiers add, so nothing lent can make a technique permanent.
      def requirement_value(e, sid, learned_only)
        return skill_value(e, sid) unless learned_only

        learned_skill?(e, sid) ? skill_value(e, sid, :natural) : nil
      end

      def technique_problems(e, t, learned_only: false, learning: true)
        out = []
        if learning && t.learn_requires
          ok, why = Gear::Conditions.check(@engine, e, t.learn_requires)
          out << why unless ok
        end
        t.skills.each do |sid, at|
          st = @defs.skill(sid) or next
          need = skill_at(st, at)
          have = requirement_value(e, sid, learned_only)
          next if have && have + 1e-9 >= need

          r = @defs.ladder_for(st)&.rank_of(need)
          out << "#{st.name} #{r ? "Rank #{Gear::Ascension.roman(r.index + 1)}" : num(need)}"
        end
        unless t.any_skills.empty?
          ok = t.any_skills.any? do |alt|
            alt.all? { |sid, at| (st = @defs.skill(sid)) && (v = requirement_value(e, sid, learned_only)) && v + 1e-9 >= skill_at(st, at) }
          end
          out << "one of: #{t.any_skills.map { |alt| alt.map { |sid, at| "#{@defs.skill(sid)&.name || sid} #{at}" }.join(' and ') }.join('; or ')}" unless ok
        end
        if t.requires
          ok, why = Gear::Conditions.check(@engine, e, t.requires)
          out << why unless ok
        end
        if t.mode == "equipment" && t.equipment
          ok, why = Gear::Conditions.check(@engine, e, t.equipment)
          out << "the right equipment (#{why})" unless ok
        end
        if t.mode == "quest" && t.quest
          log = e.respond_to?(:quest_log) ? e.quest_log : { "completed" => {} }
          out << "the quest #{quest_title(t.quest)} completed" unless (log["completed"] || {}).key?(t.quest)
        end
        out
      end

      # What using a technique needs besides knowing it: its "equipment"
      # condition, whatever its mode (an equipment-mode technique's is part
      # of its requirements already). Learning never needs the equipment.
      def technique_use_problems(e, t)
        return [] if t.equipment.nil? || t.mode == "equipment"

        ok, why = Gear::Conditions.check(@engine, e, t.equipment)
        ok ? [] : ["the right equipment (#{why})"]
      end

      def techniques_for(e, kind: nil)
        @defs.techniques.values.select { |t| kind.nil? || t.kind == kind.to_s }.map { |t| [t, *technique_status(e, t.id)] }
      end

      # The three below answer what a list of a thousand techniques
      # is asked again and again, without working out why each one is locked:
      # the skills it needs are looked at first, each skill's value once
      # (memo: a Hash kept for one list), and most stop there. They agree
      # with #technique_status and #technique_check, always.

      # The techniques a character has learned.
      def known_techniques(e)
        known = known_ids(e)
        known.empty? ? [] : @defs.techniques.each_value.select { |t| known[t.id] }
      end

      # Those open to use without having to be learned now: learned, or lent
      # or given by equipment (usable at this moment or not).
      def techniques_at_hand(e)
        memo = {}
        known = known_ids(e)
        @defs.techniques.each_value.select do |t|
          known[t.id] || (!skills_short?(e, t, memo) && %i[access lent].include?(technique_status(e, t.id).first))
        end
      end

      # #technique_check, as yes or no.
      def technique_usable?(actor, action_id, memo = {})
        return true unless skills? && actor.is_a?(Character)

        list = technique_actions[action_id.to_s] or return true
        known = memo[:known] ||= known_ids(actor)
        list.any? do |t|
          next false if !known[t.id] && skills_short?(actor, t, memo)

          status, why = technique_status(actor, t.id)
          (status == :learned && why.empty?) || status == :access || (status == :lent && technique_use_problems(actor, t).empty?)
        end
      end

      # A skill it needs is missing or too low (one of the things that make
      # an unlearned technique :locked; see #technique_problems).
      def skills_short?(e, t, memo)
        t.skills.any? do |sid, at|
          seen = memo[sid] ||= {}
          next seen[at] if seen.key?(at)

          st = @defs.skill(sid)
          have = seen.fetch(:value) { seen[:value] = requirement_value(e, sid, false) } if st
          seen[at] = st ? !(have && have + 1e-9 >= skill_at(st, at)) : false
        end
      end

      def known_ids(e) = block(e)&.skill_state&.dig("k") || {}
      private :skills_short?, :known_ids

      # Learns a technique (it must be available, unless forced).
      def learn_technique(e, tid, via: "script", by: nil, force: false)
        t = technique!(tid)
        return false if technique_known?(e, t.id)

        unless force
          status, why = technique_status(e, t.id)
          raise ValidationError, "You can't learn #{t.name} yet: #{why.join('; ')}." if status == :locked
          raise ValidationError, "#{t.name} is used, not learned: it comes with the equipment." if status == :access
          raise ValidationError, "You can use #{t.name} only while your lent skill lasts; to learn it you need #{why.join('; ')} of your own." if status == :lent
          if !%w[script admin].include?(via.to_s) && t.mode != via.to_s && !(t.mode == "auto")
            raise ValidationError, "#{t.name} is learned #{t.hint || mode_words(t.mode)}."
          end
        end
        transaction(e, by: by, reason: :technique_learned) do |tx|
          tx.block.sk_change! { |s| s["k"][t.id] = { "at" => now.round, "via" => via.to_s } }
          tx.skill_touch(t.skills.keys.first || "") if t.skills.keys.first
        end
        @engine.events.publish(:technique_learned, entity: e, technique: t.id, kind: t.kind, via: via.to_s)
        tell(e, "{bgreen}You have learned #{t.name}.{x}", progress: true)
        @changed_skills&.[]=(e, true) if e.is_a?(Character)
        true
      end

      # A quest by its name, never its id.
      def quest_title(id)
        q = @engine.respond_to?(:quests) && @engine.quests.respond_to?(:definition) ? @engine.quests.definition(id) : nil
        (q.respond_to?(:name) ? q.name : nil) || id.to_s.split(":").last.split("_").map(&:capitalize).join(" ")
      end

      def mode_words(mode)
        { "trainer" => "from a trainer", "book" => "from a book or scroll", "quest" => "through a quest",
          "equipment" => "only with the right equipment", "script" => "only as the game gives it", "auto" => "by itself" }[mode]
      end

      # Techniques whose mode is "auto" are learned the moment they open
      # (and announced as unlocked); the others are announced as available.
      def auto_techniques(e)
        b = block(e) or return
        seen = (b.instance_variable_get(:@tech_seen) || b.instance_variable_set(:@tech_seen, {}))
        have = {} # (1.0.35: each skill looked up once, and most techniques passed over by it alone)
        @defs.techniques.each_value do |t|
          next if b.skill_state["k"].key?(t.id)
          next unless skills_met?(e, t, have) && technique_problems(e, t).empty?

          own = technique_problems(e, t, learned_only: true).empty?
          if !own && t.mode != "equipment"
            # opened only by lent access: usable while it lasts, never learned from it
            next if seen["lent:#{t.id}"]

            seen["lent:#{t.id}"] = true
            @engine.events.publish(:technique_unlocked, entity: e, technique: t.id, kind: t.kind, mode: "lent", learned: false)
            tell(e, "{cyan}You can use #{t.name} while your lent skill lasts.{x}", progress: true)
          elsif t.mode == "auto"
            transaction(e, reason: :technique_learned) do |tx|
              tx.block.sk_change! { |s| s["k"][t.id] = { "at" => now.round, "via" => "auto" } }
              tx.skill_touch(t.skills.keys.first) if t.skills.keys.first
            end
            @engine.events.publish(:technique_unlocked, entity: e, technique: t.id, kind: t.kind, mode: "auto", learned: true)
            tell(e, "{bgreen}You can now use #{t.name}.{x}", progress: true)
          elsif !seen[t.id] && t.mode != "equipment"
            seen[t.id] = true
            @engine.events.publish(:technique_unlocked, entity: e, technique: t.id, kind: t.kind, mode: t.mode, learned: false)
            tell(e, "{cyan}#{t.name} is open to you now (#{t.hint || mode_words(t.mode)}).{x}", progress: true)
          end
        end
      end

      # Whether the skills a technique names are high enough: the first of
      # technique_problems' reasons, without its words.
      def skills_met?(e, t, have)
        t.skills.all? do |sid, at|
          st = @defs.skill(sid) or next true
          v = have.fetch(sid) { have[sid] = requirement_value(e, sid, false) }
          v && v + 1e-9 >= skill_at(st, at)
        end
      end

      # Whether a combat action may be used (nil: yes; else why not). Only
      # actions some technique names are gated: every other action works as
      # before.
      # Players only: NPCs use the actions their prototypes give them.
      def technique_check(actor, action_id)
        return nil unless skills? && actor.is_a?(Character)

        list = technique_actions[action_id.to_s] or return nil
        best = nil
        list.each do |t|
          status, why = technique_status(actor, t.id)
          return nil if status == :learned && why.empty?
          return nil if status == :access
          if status == :lent
            use = technique_use_problems(actor, t)
            return nil if use.empty?

            why = use
          end

          best ||= if %i[learned lent].include?(status) then "#{t.name} needs #{why.join('; ')}"
                   elsif status == :available then "you haven't learned #{t.name} (#{mode_words(t.mode)})"
                   else "#{t.name} needs #{why.join('; ')}"
                   end
        end
        best
      end

      def technique_actions
        key = @defs.version
        return @tech_actions[1] if @tech_actions && @tech_actions[0] == key

        idx = {}
        @defs.techniques.each_value { |t| (idx[t.action] ||= []) << t if t.action }
        @tech_actions = [key, idx.freeze]
        @tech_actions[1]
      end

      # The technique a completed combat action was used as (players: the one
      # that let them use it; NPCs: the first that names it).
      def technique_for_action(actor, action_id)
        list = technique_actions[action_id.to_s] or return nil
        return list.first unless actor.is_a?(Character)

        list.find do |t|
          status, why = technique_status(actor, t.id)
          case status
          when :learned then why.empty?
          when :access then true
          when :lent then technique_use_problems(actor, t).empty?
          else false
          end
        end
      end

      # A technique's own effects when its action completes (restore,
      # modifier, state), then practice for what it did. Effects that change
      # nothing (healing the unhurt) give no practice.
      def technique_used(act, actor)
        return unless skills? && act && actor && !act.cancelled
        return if @practising

        t = technique_for_action(actor, act.defn.id) or return
        done = Array(t.effects).sum { |x| technique_effect(actor, act, t, x) }
        @engine.events.publish(:technique_used, entity: actor, technique: t.id, action: act.defn.id, act: act, changed: done)
        return unless done.positive? || act.defn["sets_state"] # (1.0.36: a stance taken counts too)

        target = Array(act.targets).first
        return if Array(act.targets).any? { |x| @engine.combat.practice_withholds?(x, "skills") } # training, not practice

        award_rules(actor, "technique", "tech:#{act.id}", true, { "techniques" => [t.id] },
                    repeat_key: target && !target.equal?(actor) ? "t:#{target.respond_to?(:id) ? target.id : target.object_id}" : "self:#{t.id}")
      end

      # Returns how many entities it changed.
      def technique_effect(actor, act, t, x)
        who = case x["to"].to_s
              when "target" then Array(act.targets).first(1)
              when "allies" then technique_allies(actor)
              else [actor]
              end
        amount = x["amount"].to_f + (x["scale"] || {}).sum { |sid, w| w.to_f * (skill_value(actor, sid) || (@defs.stat(sid) && !@defs.stat(sid).skill? ? value(actor, sid).to_f : 0)).to_f }
        who.compact.sum do |e|
          YamiMUD.best_effort("technique #{t.id}") do
            if x["restore"]
              next 0 unless block(e)&.has_resource?(resource_id(x["restore"]))

              got = restore(e, x["restore"], amount, reason: :technique).to_f
              note_support(actor, e, got) if got.positive?
              present_effect(actor, e, kind: :heal, name: t.name, amount: got, resource: resource_id(x["restore"]))
              got.positive? ? 1 : 0
            elsif x["modifier"]
              m = x["modifier"]
              spec = { "id" => "tech:#{t.id}:#{Array(t.effects).index(x)}", "op" => m["op"] || "add",
                       "value" => (m.key?("value") ? m["value"].to_f : 0) + (x["scale"] ? amount - x["amount"].to_f : 0),
                       "source" => "technique:#{t.id}", "category" => PASSIVE, "persistence" => "transient" }
              m["resource"] ? spec.merge!("stat" => m["resource"], "target" => m["target"] || "max") : spec["stat"] = m["stat"]
              spec["duration"] = (x["duration"] || m["duration"]).to_f if x["duration"] || m["duration"]
              refreshed = block(e).modifiers.any? { |mm| mm.id == spec["id"] }
              transaction(e, reason: :technique) do |tx|
                tx.remove(spec["id"]) if refreshed # (refreshed, never stacked)
                tx.apply(spec)
              end
              # refreshing an effect the ally already has is no new support
              note_support(actor, e, SUPPORT_EFFECT_POINTS, kind: "aid") unless refreshed
              present_effect(actor, e, kind: :buff, name: t.name, duration: spec["duration"])
              1
            elsif x["state"]
              c = @engine.combat
              had = c.respond_to?(:has_state?) && c.has_state?(e, x["state"])
              ok = c.respond_to?(:set_state) && c.set_state(e, x["state"], source: "technique:#{t.id}", duration: x["duration"])
              # a protective state newly given to an ally is support too
              note_support(actor, e, SUPPORT_EFFECT_POINTS, kind: "aid") if ok && !had
              sd = c.respond_to?(:defs) ? c.defs.state(x["state"].to_s) : nil
              present_effect(actor, e, kind: :state, name: sd&.name || x["state"].to_s.tr("_", " "),
                                       duration: x["duration"] || sd&.[]("duration"), ok: ok)
              ok ? 1 : 0
            else 0
            end
          end.to_i.tap { |n| tell(e, x["message"]) if n.positive? && x["message"] && e.equal?(actor) }
        end
      end

      # Support points for an effect that isn't healing (a buff,
      # a protective state) given to an ally in a fight.
      SUPPORT_EFFECT_POINTS = 10

      # Told through the combat feed (Combat::Feed#present_effect):
      # words only, after the effect was applied.
      def present_effect(actor, target, **kw)
        c = @engine.combat
        c.present_effect(actor, target, **kw) if c.respond_to?(:present_effect) && c.enabled?
      end

      def note_support(actor, ally, amount, kind: "heal")
        c = @engine.combat
        c.note_support(actor, ally, amount, kind: kind) if c.respond_to?(:note_support)
      end

      # The user and those here on their side.
      def technique_allies(actor)
        room = actor.respond_to?(:room) ? actor.room : nil
        return [actor] unless room

        c = @engine.combat
        [actor] + room.contents.select do |o|
          next false if o.equal?(actor) || !(o.is_a?(Character) || o.is_a?(Mobile))

          c.respond_to?(:ally?) && YamiMUD.best_effort("skills: ally") { c.ally?(actor, o) } == true
        end
      end

      # Techniques whose action is no combat action here.
      def technique_action_problems
        c = @engine.combat
        return [] unless c.respond_to?(:enabled?) && c.enabled? && c.respond_to?(:action_def)

        @defs.techniques.values.select { |t| t.action && c.action_def(t.action).nil? }
             .map { |t| "skill_technique #{t.id}: no combat action #{t.action}" }
      end

      # -- passives ------------------------------------------------------------------------------

      # A skill's passive modifiers at the thresholds reached, as transient
      # modifiers (category "skill", source "skill:<id>"), applied as the
      # difference from what the entity has (never doubled).
      def refresh_skill_passives(e)
        b = block(e) or return
        return if @refreshing_passives&.[](e)

        (@refreshing_passives ||= {}.compare_by_identity)[e] = true
        begin
          desired = {}
          @defs.skills.each_value do |st|
            next unless b.skill_access?(st.id)

            v = b.natural(st.id).to_f
            v = b.effective(st.id).to_f if !b.skill_learned?(st.id) # (temporary access: what it gives)
            Array(st.skill["passives"]).each_with_index do |pa, i|
              next if v + 1e-9 < skill_at(st, pa["at"] || 0)

              Array(pa["mods"]).each_with_index do |m, n|
                id = "skp:#{st.id}:#{i}:#{n}"
                spec = { "id" => id, "source" => "skill:#{st.id}", "category" => PASSIVE, "op" => m["op"] || "add",
                         "value" => m["value"].to_f, "persistence" => "transient" }
                m["resource"] ? spec.merge!("stat" => m["resource"], "target" => m["target"] || "max") : spec["stat"] = m["stat"]
                spec["stacking"] = m["stacking"] if m["stacking"]
                desired[id] = spec
              end
            end
          end
          have = b.modifiers.select { |m| m.category == PASSIVE && m.id.start_with?("skp:") }
          remove = have.reject { |m| (d = desired[m.id]) && (m.value - d["value"]).abs < 1e-9 && m.op == d["op"] }.map(&:id)
          add = desired.reject { |id, _| have.any? { |m| m.id == id } && !remove.include?(id) }
          return if remove.empty? && add.empty?

          transaction(e, reason: :skill_passives) do |tx|
            remove.each { |id| tx.remove(id) }
            add.each_value do |spec|
              tx.apply(spec)
            rescue ValidationError => ex
              Log.warn("skills: passive #{spec['id']} skipped: #{ex.message}")
            end
          end
        ensure
          @refreshing_passives.delete(e)
        end
      end

      # Data effects of skills reached (for systems and packs to read):
      # [{"skill", ...effect}].
      def skill_effects(e)
        b = block(e) or return []
        @defs.skills.values.flat_map do |st|
          next [] unless b.skill_access?(st.id)

          v = b.effective(st.id).to_f
          Array(st.skill["passives"]).select { |pa| v + 1e-9 >= skill_at(st, pa["at"] || 0) }
                                    .flat_map { |pa| Array(pa["effects"]).map { |x| x.merge("skill" => st.id) } }
        end
      end

      # -- temporary access ----------------------------------------------------------------------

      # Grants access to a skill from a source, for now: value (added to
      # its proficiency while the source lasts; the highest source counts),
      # duration (seconds; nil: until revoked). Saved, so it survives a
      # restart; never makes the skill learned.
      def grant_skill_access(e, id, source:, value: 0, duration: nil, by: nil)
        st = skill!(id)
        src = source.to_s
        raise ValidationError, "a source is needed" if src.empty?

        ensure_stats(e)
        transaction(e, by: by, reason: :skill_access) do |tx|
          tx.block.sk_change! do |s|
            g = (s["tg"][src] ||= { "s" => {}, "u" => nil })
            g["s"][st.id] = value.to_f
            g["u"] = duration ? now + duration.to_f : nil
          end
          tx.skill_touch(st.id)
        end
        apply_temp_values(e)
        @engine.events.publish(:skill_access_granted, entity: e, skill: st.id, source: src, value: value.to_f, until: duration && now + duration.to_f)
        after_skill_change(e, st)
        true
      end

      # Removes one source's access (and only that source's).
      def revoke_skill_source(e, source, by: nil)
        b = block(e) or return []
        src = source.to_s
        gone = []
        if b.skill_state["tg"].key?(src)
          gone = b.skill_state["tg"][src]["s"].keys
          transaction(e, by: by, reason: :skill_access) do |tx|
            tx.block.sk_change! { |s| s["tg"].delete(src) }
            gone.each { |id| tx.skill_touch(id) }
          end
        end
        if b.skill_temp.key?(src)
          gone |= b.skill_temp[src].keys
          b.skill_temp = b.skill_temp.except(src)
        end
        return [] if gone.empty?

        apply_temp_values(e)
        gone.each { |id| @engine.events.publish(:skill_access_removed, entity: e, skill: id, source: src) }
        after_skill_change(e)
        gone
      end

      # Derived sources, worked out again: worn equipment (items, active
      # sets, ascension tiers), and every pack's skill_source. Only what
      # changed is announced.
      def refresh_skill_sources(e)
        return unless skills?

        b = block(e) or return
        now_src = derived_sources(e)
        was = b.skill_temp
        return expire_grants(e) if was == now_src

        b.skill_temp = now_src
        apply_temp_values(e)
        (was.keys | now_src.keys).each do |src|
          a = was[src] || {}
          c = now_src[src] || {}
          (c.keys - a.keys).each { |id| @engine.events.publish(:skill_access_granted, entity: e, skill: id, source: src, value: c[id], until: nil) }
          (a.keys - c.keys).each { |id| @engine.events.publish(:skill_access_removed, entity: e, skill: id, source: src) }
        end
        after_skill_change(e)
      end

      def expire_grants(e)
        b = block(e) or return
        t = now
        done = b.skill_state["tg"].select { |_, g| g["u"] && g["u"] <= t }.keys
        done.each { |src| revoke_skill_source(e, src) }
      end

      def derived_sources(e)
        out = {}
        g = @engine.gear
        if g.enabled? && Gear.holder?(e)
          st = g.state(e)
          (st.active || []).each do |item|
            v = g.view(item)
            add_source(out, "item:#{item.id}", v.gear_data["skills"])
            g.item_ascension(item).each do |tid, x|
              t = g.defs.enhancement(tid) or next
              (1..x["tier"]).each { |i| add_source(out, "ascension:#{item.id}", g.ascension_tier_def(t, i)&.[]("skills")) }
            end
          end
          (st.sets || {}).each do |sid, i|
            s = g.defs.set(sid) or next
            Array(i["thresholds"]).each { |c| add_source(out, "set:#{sid}", s["bonuses"][c.to_s]&.[]("skills")) }
          end
        end
        ap = @engine.appearance
        if ap.respond_to?(:transformations) && e.respond_to?(:appearance_data?) && e.appearance_data?
          YamiMUD.best_effort("skills: transformations") do
            ap.transformations(e).each { |x, d| add_source(out, "transformation:#{d.id}", d["skills"]) if d["skills"] }
          end
        end
        (@defs.hooks[:skill_sources] || {}).each do |name, hook|
          r = guarded("skill_source #{name}") { hook.call(e, api) }
          add_source(out, "#{name}", r) if r.is_a?(Hash)
        end
        out
      end

      def add_source(out, src, h)
        return unless h.is_a?(Hash) || h.is_a?(Array)

        h = h.to_h { |k| [k, 0] } if h.is_a?(Array)
        h.each do |id, v|
          next unless @defs.skill(id.to_s)

          (out[src] ||= {})[id.to_s] = [out[src][id.to_s].to_f, v == true ? 0.0 : v.to_f].max
        end
      end

      # The values temporary sources add: one transient modifier per skill,
      # the highest of its sources (they don't add up unless the policy
      # says "stack").
      def apply_temp_values(e)
        b = block(e) or return
        t = now
        vals = Hash.new { |h, k| h[k] = [] }
        b.skill_temp.each_value { |h| h.each { |id, v| vals[id] << v } }
        b.skill_state["tg"].each_value { |g| next if g["u"] && g["u"] <= t; g["s"].each { |id, v| vals[id] << v } }
        stack = skill_policy("temporary_stacking") == "stack"
        desired = vals.to_h { |id, l| ["#{TEMP_PREFIX}#{id}", [id, stack ? l.sum : l.max]] }.reject { |_, (_, v)| v.zero? }
        have = b.modifiers.select { |m| m.id.start_with?(TEMP_PREFIX) }
        remove = have.reject { |m| (d = desired[m.id]) && (m.value - d[1]).abs < 1e-9 }.map(&:id)
        add = desired.reject { |id, _| have.any? { |m| m.id == id } && !remove.include?(id) }
        return if remove.empty? && add.empty?

        transaction(e, reason: :skill_access) do |tx|
          remove.each { |id| tx.remove(id) }
          add.each { |mid, (sid, v)| tx.apply("id" => mid, "stat" => sid, "op" => "add", "value" => v, "source" => "skill_access", "category" => PASSIVE, "persistence" => "transient") }
        end
      end

      # -- trainers ------------------------------------------------------------------------------

      # Trainers here: [[trainer, npc]].
      def trainers_here(actor)
        room = actor.respond_to?(:room) ? actor.room : nil
        return [] unless room

        room.contents.grep(Mobile).flat_map do |npc|
          @defs.trainers.values.select { |t| npc.proto_id && t.npcs.include?(npc.proto_id) }.map { |t| [t, npc] }
        end
      end

      # A trainer here teaching a skill or technique: [trainer, npc, spec].
      def trainer_for(actor, what)
        trainers_here(actor).each do |t, npc|
          return [t, npc, t.skills[what]] if t.skills.key?(what)
          return [t, npc, {}] if t.techniques.include?(what)
        end
        nil
      end

      def training_quote(actor, sid, t, spec)
        st = skill!(sid)
        v = skill_value(actor, st.id, :natural) || 0.0
        max = (spec["max"] || skill_cap(st)).to_f
        xp = [(spec["xp"] || 25).to_f, [max - v, 0].max].min
        vars = { "level" => v, "current" => v, "value" => v, "tier" => 0 }
        fee = (spec["fee"] || t.fee || {}).to_h { |c, f| [c.to_s, Gear::Formula.eval(f, vars).ceil] }.reject { |_, n| n <= 0 }
        { "skill" => st.id, "value" => v, "max" => max, "xp" => xp, "fee" => fee,
          "materials" => Array(spec["materials"] || t.materials), "learn" => !learned_skill?(actor, st.id) }
      end

      def training_problems(actor, sid, t, spec, npc)
        st = skill!(sid)
        out = []
        if t.requires
          ok, why = Gear::Conditions.check(@engine, actor, t.requires)
          out << "#{npc.name} won't teach you: you need #{why}." unless ok
        end
        if spec["requires"]
          ok, why = Gear::Conditions.check(@engine, actor, spec["requires"])
          out << "You need #{why}." unless ok
        end
        if spec["min"] && (skill_value(actor, st.id, :natural) || 0) < spec["min"].to_f
          out << "#{npc.name} teaches #{st.name} only from #{num(spec['min'])}."
        end
        q = training_quote(actor, st.id, t, spec)
        out.concat(skill_problems(actor, st.id, via: "trainer")) if q["learn"]
        out << "#{npc.name} has taught you all of #{st.name} they can (#{num(q['max'])})." if !q["learn"] && q["xp"] <= 0
        out
      end

      # Trains a skill (learning it first if need be) or teaches a
      # technique, at a trainer here (or the one given): fee and materials
      # through the economy, all or nothing. Returns what happened.
      def train(actor, what, npc: nil, by: nil)
        list = npc ? trainers_here(actor).select { |_, n| n.equal?(npc) } : trainers_here(actor)
        raise ValidationError, "No one here trains anyone." if list.empty?

        tech = @defs.technique(what.to_s) || @defs.find_technique(what)
        st = @defs.skill(what.to_s) || @defs.find_skill(what)
        if tech && (!st || tech.id == what.to_s) && list.any? { |t, _| t.techniques.include?(tech.id) }
          t, n = list.find { |x, _| x.techniques.include?(tech.id) }
          return train_technique(actor, tech, t, n, by: by)
        end
        raise ValidationError, "There is no skill #{what}." unless st

        t, n = list.find { |x, _| x.skills.key?(st.id) }
        raise ValidationError, "No one here teaches #{st.name}." unless t

        spec = t.skills[st.id]
        problems = training_problems(actor, st.id, t, spec, n)
        raise ValidationError, problems.first unless problems.empty?

        q = training_quote(actor, st.id, t, spec)
        gained = 0.0
        pay(actor, n, q["fee"], q["materials"], "training") do
          learn_skill(actor, st.id, via: "trainer", force: true) if q["learn"]
          gained = award_skill_xp(actor, st.id, q["xp"], source: "trainer:#{t.id}", limit: q["max"])
        end
        @engine.events.publish(:training_completed, entity: actor, skill: st.id, trainer: t.id, npc: n, xp: gained, fee: q["fee"])
        tell(actor, "#{n.name.capitalize} trains you in #{st.name}#{gained.positive? ? " (+#{num(gained)})" : ''}.")
        { "skill" => st.id, "xp" => gained, "learned" => q["learn"], "fee" => q["fee"] }
      end

      def train_technique(actor, tech, t, npc, by: nil)
        status, why = technique_status(actor, tech.id)
        raise ValidationError, "You already know #{tech.name}." if status == :learned
        raise ValidationError, "You aren't ready for #{tech.name}: #{why.join('; ')}." if status == :locked
        raise ValidationError, "#{tech.name} can't be learned from lent skill: you need #{why.join('; ')} of your own." if status == :lent

        if t.requires
          ok, w = Gear::Conditions.check(@engine, actor, t.requires)
          raise ValidationError, "#{npc.name} won't teach you: you need #{w}." unless ok
        end
        fee = (t.fee || {}).to_h { |c, f| [c.to_s, Gear::Formula.eval(f, { "level" => 0 }).ceil] }.reject { |_, n| n <= 0 }
        pay(actor, npc, fee, Array(t.materials), "training") { learn_technique(actor, tech.id, via: "trainer", force: true) }
        @engine.events.publish(:training_completed, entity: actor, technique: tech.id, trainer: t.id, npc: npc, xp: 0, fee: fee)
        { "technique" => tech.id, "fee" => fee }
      end

      # Fee and materials through one economy unit; the block (the skill's
      # changes) runs inside it, so a refusal anywhere changes nothing.
      def pay(actor, npc, fee, materials, sink)
        eco = @engine.economy
        g = @engine.gear
        eco.atomic do
          unless materials.empty?
            raise ValidationError, "Materials need the equipment system." unless g.enabled?

            r = Gear::Def.new(:recipe, "skill_materials", { "name" => "training", "inputs" => materials, "outputs" => [] }, "skills")
            pl = g.plan(actor, r)
            raise ValidationError, pl.problems.first unless pl.problems.empty?

            pl.takes.each { |_, chosen| chosen.each { |i, n, _| eco.set_aside(i, n) } }
          end
          payee = npc && g.enabled? ? g.fee_payee(npc, actor) : nil
          fee.each { |cur, n| eco.charge(actor, cur, n, to: payee, sink: sink, by: actor, meta: { "for" => sink }) }
          snap = block(actor) && Skills.copy_state(block(actor).skill_state)
          prog = block(actor)&.instance_variable_get(:@prog)&.dup
          eco.on_rollback do
            b = block(actor)
            if b && snap
              b.instance_variable_set(:@sk, snap)
              b.instance_variable_set(:@prog, prog)
              b.changed!
              b.invalidate!
              dirty(actor, soft: false)
            end
          end
          yield
        end
      end

      # -- instructors, books, training equipment, practice --------------------------------------

      # A player teaches another (both here): up to a share of the
      # instructor's own proficiency, once per cooldown per pair.
      def teach(instructor, student, sid)
        st = skill!(sid)
        ins = st.skill["instructor"] || {}
        raise ValidationError, "You can only teach someone who is here." unless student.respond_to?(:room) && student.room.equal?(instructor.room)
        raise ValidationError, "You can't teach yourself." if student.equal?(instructor)
        raise ValidationError, "#{st.name} can't be taught by players." unless via_allowed?(st, "instructor")

        mine = skill_value(instructor, st.id, :natural)
        raise ValidationError, "You haven't learned #{st.name}." unless mine && learned_skill?(instructor, st.id)
        raise ValidationError, "You need #{st.name} #{num(ins['min'] || 400)} to teach it." if mine < (ins["min"] || 400).to_f

        key = [instructor.id, student.id, st.id]
        last = (@taught ||= {})[key]
        cd = (ins["cooldown"] || 3600).to_f
        raise ValidationError, "You have taught #{student.name} #{st.name} recently." if last && now - last < cd

        limit = mine * (ins["share"] || 0.5).to_f
        theirs = skill_value(student, st.id, :natural) || 0.0
        raise ValidationError, "#{student.name} knows as much of #{st.name} as you can teach." if theirs >= limit

        learn_skill(student, st.id, via: "instructor") unless learned_skill?(student, st.id)
        gained = award_skill_xp(student, st.id, (ins["xp"] || 20).to_f, source: "instructor:#{instructor.id}", limit: limit)
        @taught[key] = now
        @taught.shift while @taught.size > 4096
        @engine.events.publish(:training_completed, entity: student, skill: st.id, instructor: instructor, xp: gained, fee: {})
        gained
      end

      # Reads a skill book or scroll (gear field "teaches_skill"): learns
      # the skill or technique, or gains experience; used up if it says so.
      def use_skill_item(actor, item)
        g = @engine.gear
        spec = g.enabled? && g.gear?(item) ? g.view(item).gear_data["teaches_skill"] : nil
        raise ValidationError, "#{item.name} teaches nothing." unless spec

        via = (spec["kind"] || "book").to_s
        if spec["requires"]
          ok, why = Gear::Conditions.check(@engine, actor, spec["requires"])
          raise ValidationError, "You can't make sense of it yet: you need #{why}." unless ok
        end
        out = {}
        eco = @engine.economy
        eco.atomic do
          if spec["technique"]
            t = technique!(spec["technique"])
            status, why = technique_status(actor, t.id)
            raise ValidationError, "You already know #{t.name}." if status == :learned
            raise ValidationError, "You aren't ready for #{t.name}: #{why.join('; ')}." if status == :locked
            raise ValidationError, "#{t.name} can't be learned from lent skill: you need #{why.join('; ')} of your own." if status == :lent

            learn_technique(actor, t.id, via: "book", force: true)
            out["technique"] = t.id
          end
          if spec["skill"]
            st = skill!(spec["skill"])
            unless learned_skill?(actor, st.id)
              problems = skill_problems(actor, st.id, via: via)
              raise ValidationError, problems.first unless problems.empty?

              learn_skill(actor, st.id, via: via, force: true, start: spec["start"])
              out["learned"] = st.id
            end
            out["xp"] = award_skill_xp(actor, st.id, spec["xp"].to_f, source: "#{via}:#{item.proto_id}") if spec["xp"]
          end
          eco.set_aside(item, 1) if spec["consume"] != false
        end
        out
      end

      # Practises a skill with training equipment here (gear field
      # "training": {"skills": {id => xp}}), or alone where the skill allows.
      def practice(actor, sid)
        st = skill!(sid)
        g = @engine.gear
        eq = nil
        if g.enabled?
          pool = (actor.room ? actor.room.contents.grep(Item) : []) + actor.items
          eq = pool.find { |i| g.gear?(i) && (tr = g.view(i).gear_data["training"]) && (tr["skills"] || {}).key?(st.id) }
        end
        raise ValidationError, "You have no access to #{st.name}." unless skill_access?(actor, st.id)

        if eq
          raise ValidationError, "#{st.name} isn't trained that way." unless via_allowed?(st, "training")

          xp = (g.view(eq).gear_data["training"]["skills"][st.id]).to_f
          key = "train:#{eq.id}"
        else
          rule = Array(st.skill["practice"]).find { |r| r["on"] == "custom" && r["event"] == "practice" }
          raise ValidationError, "There is nothing here to practise #{st.name} with." unless rule

          xp = rule["xp"].to_f
          key = "self"
        end
        practise!(actor, st, xp, key: key, source: eq ? "training" : "practice", cooldown: nil) || 0.0
      end

      def forget_practice(entity)
        @practice_mem&.delete(entity)
        return unless entity.is_a?(Character)

        @changed_skills&.delete(entity)
        @sent_skills&.delete_if { |s, _| s.character.nil? || s.character.equal?(entity) }
      end

      # One practice award, with the anti-exploit rules: a cooldown per
      # skill, a daily cap, diminishing returns for repeating the same key
      # (target, action) inside the repeat window, and never while another
      # award is being made (no award earns another).
      def practise!(e, st, xp, key:, source:, cooldown: nil, op: nil)
        return 0.0 unless xp.positive? && block(e)
        return 0.0 if @practising

        mem = (@practice_mem ||= {}.compare_by_identity)[e] ||= {}
        t = now
        rec = (mem[st.id] ||= { "last" => -1e18, "keys" => {} })
        cd = (cooldown || skill_policy("practice_cooldown")).to_f
        return 0.0 if t - rec["last"] < cd

        win = skill_policy("repeat_window").to_f
        rec["keys"].delete_if { |_, (at, _)| t - at > win }
        n = rec["keys"].dig(key, 1).to_i
        amount = xp * (skill_policy("repeat_decay").to_f**n)
        return 0.0 if amount < xp * 0.05

        day = (t / 86_400).floor
        b = block(e)
        pd = b.skill_state["pd"][st.id]
        used = pd && pd[0] == day ? pd[1] : 0.0
        cap = skill_policy("practice_daily").to_f
        amount = [amount, cap - used].min
        return 0.0 unless amount.positive?

        @practising = true
        gained = begin
          award_skill_xp(e, st.id, amount, source: source, op: op, practice: true)
        ensure
          @practising = false
        end
        return 0.0 unless gained.positive?

        rec["last"] = t
        rec["keys"][key] = [t, n + 1]
        transaction(e, reason: :skill_practice) { |tx| tx.block.sk_change! { |s| s["pd"][st.id] = [day, used + amount] } }
        gained
      end

      # -- practice from the engine's events --------------------------------------------------------

      def start_skills
        @engine.events.unsubscribe_owner(:skills)
        @changed_skills = {}.compare_by_identity
        return unless skills?

        ev = @engine.events
        ev.subscribe(:combat_damage_applied, owner: :skills) { |x| from_combat(x, "combat_hit") }
        ev.subscribe(:combat_defense_succeeded, owner: :skills) { |x| from_defense(x) }
        ev.subscribe(:combat_action_completed, owner: :skills) { |x| technique_used(x[:act], x[:actor]) }
        ev.subscribe(:item_crafted, owner: :skills) { |x| from_event(x[:actor], "craft", "craft:#{x[:job]}", x[:outcome].to_s != "failure", "disciplines" => discipline_of(x[:recipe]), "recipes" => [x[:recipe].to_s]) }
        ev.subscribe(:resource_extracted, owner: :skills) { |x| from_event(x[:character], "extract", "ext:#{x[:deposit]}:#{x[:resource]}", true, "resources" => [x[:resource].to_s], "deposits" => [x[:deposit].to_s], "categories" => category_of(x)) }
        ev.subscribe(:harvested, owner: :skills) { |x| from_event(x[:actor], "harvest", "harv:#{x[:node]&.id}", true, {}) }
        ev.subscribe(:combat_injury_treated, owner: :skills) { |x| from_treat(x) }
        ev.subscribe(:actor_entered, owner: :skills) { |x| from_explore(x) }
        ev.subscribe(:quest_completed, owner: :skills) { |x| from_grant(x[:actor], "quest", x[:quest].to_s) }
        ev.subscribe(:achievement_earned, owner: :skills) { |x| from_grant(x[:character], "achievement", x[:achievement].to_s) }
        ev.subscribe(:character_login, owner: :skills) { |x| skills_login(x[:character]) }
        ev.subscribe(:character_restored, owner: :skills) { |x| skills_login(x[:character]) }
        ev.subscribe(:character_reconnect, owner: :skills) do |x|
          @sent_skills&.delete(x[:session])
          @changed_skills[x[:character]] = true if x[:character]
        end
        # (1.0.37) What was kept for those who practised goes with them: it
        # held every character who had ever trained, and all they carried.
        ev.subscribe(:character_logout, owner: :skills) { |x| forget_practice(x[:character]) }
        ev.subscribe(:entity_destroyed, owner: :skills) { |x| forget_practice(x[:entity]) if x[:entity].is_a?(Mobile) }
        # Sources that come and go: worked out again when they change.
        %i[transformation_applied transformation_removed title_granted title_revoked title_equipped companion_summoned
           companion_dismissed companion_acquired companion_released].each do |name|
          ev.subscribe(name, owner: :skills) do |x|
            who = x[:entity] || x[:character] || x[:owner] || x[:actor]
            refresh_skill_sources(who) if who.is_a?(Character) || (who.is_a?(Entity) && block(who))
          end
        end
        (@defs.hooks[:practice_events] || {}).each_key do |name|
          ev.subscribe(name.to_sym, owner: :skills) { |x| from_custom(name, x) }
        end
        technique_action_problems.each { |p| Log.warn("skills: #{p}") }
        @engine.scheduler.cancel_owner(:skills)
        @engine.scheduler.every(30, owner: :skills, name: "skill access expiry") { world&.players&.each { |c| expire_grants(c) } }
      end

      def skills_login(c)
        return unless c
        refresh_skill_sources(c)
        apply_temp_values(c)
        refresh_skill_passives(c)
        @changed_skills[c] = true
      end

      def discipline_of(rid)
        g = @engine.gear
        g.enabled? ? [g.defs.recipe(rid.to_s)&.[]("discipline").to_s] : []
      end

      # The kind of thing taken from a deposit (ore, timber, fish).
      def category_of(event)
        x = @engine.extraction
        [(event[:category] || (x.enabled? && x.defs.resource(event[:resource].to_s)&.[]("category"))).to_s]
      end

      def practice_rules(on)
        key = [@defs.version, on]
        (@practice_idx ||= {})[key] ||= begin
          @practice_idx.delete_if { |k, _| k[0] != @defs.version }
          @defs.skills.values.flat_map { |st| Array(st.skill["practice"]).select { |r| r["on"] == on }.map { |r| [st, r] } }
        end
      end

      # The weapon's categories, tags and class and the action's kind,
      # category and use, for "when" filters.
      def combat_attrs(act)
        out = { "action_kinds" => [act.defn["kind"].to_s], "action_categories" => [act.defn["category"].to_s],
                "uses" => [act.defn["uses"].to_s], "ranged" => [%w[ranged throw].include?(act.defn["uses"].to_s).to_s] }
        g = @engine.gear
        # An ordinary attack names no weapon of its own: what it is
        # made with is in the profile decided when it was declared.
        weapon = act.weapon || ((id = act.profile&.[]("item")) && world&.find(id))
        if weapon && g.enabled? && g.gear?(weapon)
          v = g.view(weapon)
          out["weapon_categories"] = v.categories
          out["weapon_tags"] = v.tags
          out["weapon_classes"] = [v.weapon&.[]("class").to_s]
        else
          out["weapon_categories"] = []
          out["weapon_tags"] = []
          out["weapon_classes"] = []
          # An ordinary attack with empty hands is unarmed, though
          # its action says "weapon" (whatever is held).
          out["uses"] |= ["unarmed"] if act.defn["uses"].to_s == "weapon" && act.profile && act.profile["item"].nil? && act.defn["kind"].to_s == "attack"
        end
        out
      end

      def from_combat(x, on)
        o = x[:outcome] or return
        act = x[:act] or return
        actor = o.controller || o.attacker
        target = x[:target]
        return unless actor && target && !actor.equal?(target) # (never oneself)
        return if friendly?(actor, target)

        key = "t:#{target.respond_to?(:id) ? target.id : target.object_id}"
        award_rules(actor, on, "#{on}:#{act.id}:#{x[:hit]}:#{target.object_id}", true, combat_attrs(act), repeat_key: key)
        # A technique that lands is practised, though harm is all it
        # does (technique_used counts what others change; once for either).
        t = act.actor.equal?(actor) && technique_for_action(actor, act.defn.id) or return
        award_rules(actor, "technique", "tech:#{act.id}", true, { "techniques" => [t.id] }, repeat_key: key)
      end

      def from_defense(x)
        o = x[:outcome] or return
        defender = o.defender
        attacker = o.controller || o.attacker
        return unless defender && attacker && !defender.equal?(attacker)
        return if friendly?(defender, attacker)

        attrs = o.act ? combat_attrs(o.act) : {}
        award_rules(defender, "combat_defense", "def:#{o.act&.id}:#{o.object_id}", true, attrs.merge("defense" => [x[:result].to_s, (o.respond_to?(:defense) ? o.defense : nil).to_s]),
                    repeat_key: "t:#{attacker.respond_to?(:id) ? attacker.id : attacker.object_id}")
      end

      # No practice against oneself's side: allies, one's own characters
      # (the same account), or a target marked "no_practice" (prototype or
      # prop), as a practice dummy without the training field.
      def friendly?(a, b)
        return true if a.respond_to?(:account_name) && b.respond_to?(:account_name) && a.account_name && a.account_name == b.account_name
        return true if b["no_practice"] || (b.respond_to?(:proto_id) && b.proto_id && world&.prototype(b.proto_id)&.[]("no_practice"))

        c = @engine.combat
        return true if c.respond_to?(:practice_withholds?) && (c.practice_withholds?(b, "skills") || c.practice_withholds?(a, "skills")) # (1.0.26)

        c.respond_to?(:ally?) && YamiMUD.best_effort("skills: ally") { c.ally?(a, b) } == true
      end

      def from_treat(x)
        by = x[:by]
        healer = by.is_a?(Entity) ? by : nil
        return unless healer && x[:entity] && !healer.equal?(x[:entity])

        award_rules(healer, "treat", "treat:#{x[:entity].object_id}:#{x[:injury]&.[]('id')}", true, {}, repeat_key: "p:#{x[:entity].object_id}")
      end

      def from_explore(x)
        a = x[:actor]
        return unless a.is_a?(Character) && x[:room]

        t = (x[:room].respond_to?(:id) ? x[:room].id : x[:room].to_s)
        terr = world&.terrain_of(x[:room])&.id
        award_rules(a, "explore", nil, true, { "terrains" => [terr.to_s] }, repeat_key: "r:#{t}")
      end

      def from_event(actor, on, key, success, attrs)
        return unless actor && block(actor)

        award_rules(actor, on, key, success, attrs, repeat_key: key)
      end

      def from_custom(name, x)
        hook = (@defs.hooks[:practice_events] || {})[name] or return
        r = guarded("practice_event #{name}") { hook.call(x, api) }
        return unless r.is_a?(Hash) && r[:actor]
        return if r[:target] && r[:actor].equal?(r[:target])

        award_rules(r[:actor], "custom", r[:key] && "#{name}:#{r[:key]}", r.fetch(:success, true), (r[:attrs] || {}).transform_keys(&:to_s),
                    repeat_key: r[:target] ? "t:#{r[:target].object_id}" : name.to_s, event: name.to_s)
      end

      # The rules of every skill for one kind of practice: the first rule of
      # a skill whose "when" matches gives xp (or fail_xp), under the limits.
      # A duplicate event (the same key seen) gives nothing.
      def award_rules(actor, on, event_key, success, attrs, repeat_key:, event: nil)
        return unless skills? && block(actor)
        return if @practising

        if event_key
          recent = (@recent_events ||= {})
          return if recent.key?([actor.object_id, event_key])

          recent[[actor.object_id, event_key]] = true
          recent.shift while recent.size > RECENT * 16
        end
        done = {}
        practice_rules(on).each do |st, r|
          next if done[st.id]
          next if on == "custom" && r["event"] != event
          next unless when_match?(r["when"], attrs)
          next unless skill_access?(actor, st.id) || st.skill["auto"]
          next unless via_allowed?(st, PRACTICE_METHOD[on])

          xp = success ? r["xp"].to_f : r["fail_xp"].to_f
          done[st.id] = true
          practise!(actor, st, xp, key: repeat_key, source: on, cooldown: r["cooldown"])
        end
      end

      def when_match?(w, attrs)
        return true if w.nil? || w.empty?

        w.all? do |k, want|
          have = Array(attrs[k]).map(&:to_s)
          !(Array(want).map(&:to_s) & have).empty?
        end
      end

      # A quest or achievement that grants skills or techniques.
      def from_grant(actor, on, id)
        return unless actor && skills? && block(actor)

        @defs.skills.each_value do |st|
          next unless Array(st.skill["grants"]).any? { |g| g["on"] == on && g["id"].to_s == id }
          next if learned_skill?(actor, st.id)

          YamiMUD.best_effort("skills: grant") { learn_skill(actor, st.id, via: on, force: true) }
        end
        return unless on == "quest"

        @defs.techniques.each_value do |t|
          next unless t.mode == "quest" && t.quest == id && !technique_known?(actor, t.id) && technique_problems(actor, t, learned_only: true).empty?

          YamiMUD.best_effort("skills: quest technique") { learn_technique(actor, t.id, via: "quest", force: true) }
        end
      end

      # Script names (docs/SKILLS.md#script-api).
      def skill_requirements(e, id, via: nil) = skill_problems(e, id, via: via)
      def resolve_skill_unlocks(e) = auto_techniques(e)

      # -- protocols -----------------------------------------------------------------------------

      # GMCP Char.Skills for a player's own character: skills with access,
      # techniques by status.
      def skills_payload(char)
        return nil unless skills? && block(char)

        { "skills" => skill_ids(char).map do |id|
          st = @defs.skill(id)
          l = skill_level(char, id)
          { "id" => id, "name" => st.name, "category" => st.category, "parent" => st.skill["parent"], "value" => l["value"],
            "natural" => l["natural"], "rank" => l["rank"], "rank_index" => l["rank_index"], "next_at" => l["next_at"],
            "cap" => l["cap"], "percent" => l["percent"], "learned" => learned_skill?(char, id),
            "sources" => skill_sources(char, id) }.compact
        end, "techniques" => techniques_for(char).filter_map do |t, status, _|
          next if status == :locked

          { "id" => t.id, "name" => t.name, "kind" => t.kind, "status" => status.to_s, "action" => t.action }.compact
        end }
      end

      def flush_skill_protocols
        return if @changed_skills.nil? || @changed_skills.empty?

        list = @changed_skills.keys
        @changed_skills.clear
        list.each do |c|
          s = c.session or next
          data = skills_payload(c) or next
          sent = (@sent_skills ||= {}.compare_by_identity)
          next if sent[s] == data

          sent[s] = data
          s.gmcp("Char.Skills", data) if config("gmcp", true)
        end
      end

      # Progress told during a fight ("You have learned...", "You
      # can now use...", a rank, a milestone) waits for its end with the
      # fight's other news; what a technique does now is told now.
      def tell(e, text, progress: false)
        return false unless e.respond_to?(:send_text)

        cb = @engine.combat
        if progress && e.is_a?(Character) && cb.respond_to?(:hold_notices) && cb.enabled? &&
           YamiMUD.best_effort("skills: in combat") { cb.engaged?(e) }
          return cb.hold_notices(e, [text]) || true
        end
        YamiMUD.best_effort("skills: tell") { Presentation::Categories.about("quest") { e.send_text(text) } }
      end

      def num(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(2).to_s
    end
  end
end
