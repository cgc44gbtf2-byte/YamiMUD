# frozen_string_literal: true

module YamiMUD
  module Combat
    # (1.0.12) Encounter summaries (mixed into Combat::System;
    # docs/PRESENTATION.md#combat-summary): what a player did in a fight,
    # told when it ends (combat_summary: on, boss, off) and kept for
    # 'combat summary'. A tally only reads outcomes after they happen: it
    # never takes part in deciding them or in sharing rewards, and the
    # party's contributions it shows are the reward system's own figures.
    module Summary
      CT = ::YamiMUD::Presentation::CombatText
      Tally = Struct.new(:started, :dealt, :received, :absorbed, :heal_in, :heal_out, :crits, :hits, :misses, :companion,
                         :foes, :defeated, :ranked, :progress, :currency, :loot, :contribution, :last, keyword_init: true) do
        def self.fresh(now) = new(started: now, dealt: 0.0, received: 0.0, absorbed: 0.0, heal_in: 0.0, heal_out: 0.0, crits: 0,
                                  hits: 0, misses: 0, companion: 0.0, foes: [], defeated: [], ranked: false, progress: Hash.new(0.0),
                                  currency: Hash.new(0), loot: [], contribution: [], last: now)

        def anything? = (dealt + received + heal_in + heal_out + companion).positive? || hits.positive? || misses.positive?
      end

      SUMMARY_GRACE = 0.6 # seconds after the fight ends, for rewards and practice to arrive

      def tallies = (@tallies ||= {}.compare_by_identity)

      # The tally of the player behind a combatant, if one is being kept.
      def tally_of(entity, open: true)
        c = entity.is_a?(Character) ? entity : controller_of(entity)
        return nil unless c.is_a?(Character)

        t = tallies[c]
        return t if t || !open

        tallies[c] = Tally.fresh(wall_now)
      end

      # One strike, from both sides.
      def tally_strike(a, o)
        attacker = a.actor
        d = o.defender
        final = o.final.to_f
        if (t = tally_of(attacker))
          if companion?(attacker) && !controller_of(attacker).equal?(attacker)
            t.companion += final
          elsif !companion?(attacker)
            if final.positive?
              t.hits += 1
              t.dealt += final
              t.crits += 1 if o.crit
            else
              t.misses += 1
            end
          end
          note_foe(t, d)
          t.last = wall_now
        end
        if d && (t = tally_of(d)) && !companion?(d)
          t.received += final
          t.absorbed += Array(o.components).sum { |c| c.is_a?(Hash) ? c["absorbed"].to_f : 0.0 }
          note_foe(t, attacker)
          t.last = wall_now
        end
      rescue StandardError => e
        Log.exception(e, "combat: summary tally")
      end

      def note_foe(t, foe)
        return unless foe.is_a?(Mobile)

        name = ANSI.strip(foe.name.to_s)
        t.foes << name unless t.foes.include?(name) || t.foes.size >= 12
        t.ranked ||= !combat_rank(foe).nil?
      end

      def tally(kind, actor, target, amount)
        return unless kind == :heal && amount.to_f.positive?

        if (t = tally_of(actor, open: engaged?(actor)))
          t.heal_out += amount.to_f
        end
        return unless (t = tally_of(target, open: engaged?(target)))

        t.heal_in += amount.to_f
      end

      # Rewards: money given, loot left, and the party's contributions as
      # the reward system counted them.
      def tally_reward(e)
        victim = e[:victim]
        shares = e[:shares] || {}
        given = e[:given] || {}
        contrib = e[:contribution] || {}
        name = victim.respond_to?(:name) ? ANSI.strip(victim.name.to_s) : "a foe"
        corpse = @corpses.values.find { |x| x.world && x["corpse"]&.[]("defeat") == e[:defeat] }
        loot = corpse ? corpse.contents.count { |i| i.is_a?(Item) } : 0
        shares.each_key do |id|
          c = @engine.world.find(id.to_s)
          next unless c.is_a?(Character)

          t = tallies[c] or next
          t.defeated << name unless t.defeated.include?(name)
          t.ranked ||= !combat_rank(victim).nil?
          (given[id] || given[id.to_s] || {}).each { |cur, n| t.currency[cur] += n.to_i }
          t.loot << [loot, name] if loot.positive? && t.loot.none? { |_, n| n == name }
          rows = shares.filter_map do |mid, share|
            m = @engine.world.find(mid.to_s)
            next unless m && (m.equal?(c) || same_party?(c, m))

            h = contrib[mid] || contrib[mid.to_s] || {}
            [m.name, share.to_f, h["damage"].to_f, h["support"].to_f, h["taken"].to_f]
          end
          t.contribution << [name, rows] if rows.size > 1
        end
      rescue StandardError => err
        Log.exception(err, "combat: summary rewards")
      end

      def tally_progress(e)
        c = e[:entity]
        return unless c.is_a?(Character) && (t = tallies[c])

        t.progress[e[:skill].to_s] += e[:amount].to_f
      end

      # A player's fight may have ended: summed up shortly after, once the
      # rewards are in, if they are no longer fighting.
      def summary_due(entity)
        c = entity.is_a?(Character) ? entity : controller_of(entity)
        return unless c.is_a?(Character) && tallies[c]

        (@closing ||= {}.compare_by_identity)[c] = clock_now
      end

      def flush_summaries
        return if @closing.nil? || @closing.empty?

        now = clock_now
        @closing.delete_if do |c, at|
          next false if now - at < SUMMARY_GRACE
          next true unless c.world
          next true if engaged?(combatant_of(c)) # (still fighting: the tally goes on)

          finish_tally(c)
          true
        end
      end

      # (1.0.12) Messages held while a character fights (an achievement
      # earned mid-fight): given after the fight's summary, in order, under
      # one heading. Released too if a fight goes on past NOTICE_HOLD.
      NOTICE_HOLD = 300.0

      def hold_notices(c, texts)
        return if texts.nil? || texts.empty?

        n = ((@notices ||= {}.compare_by_identity)[c] ||= { at: clock_now, list: [] })
        n[:list].concat(texts)
      end

      def held_notices(c) = Array(@notices&.dig(c, :list))

      def release_notices(c)
        n = @notices&.delete(c) or return
        return if n[:list].empty? || !c.world

        r = reader_of(c)
        head = r.compact? || r.sr ? "{dim}While you fought:{x}" : "{dim}#{r.rule(2, 'light')} While you fought #{r.rule(2, 'light')}{x}"
        c.send_text("#{r.space == 'tight' ? '' : "\n"}#{head}")
        n[:list].each { |m| c.send_text(m) }
      rescue StandardError => e
        Log.exception(e, "combat: notices")
      end

      def flush_notices
        return if @notices.nil? || @notices.empty?

        now = clock_now
        @notices.keys.each do |c|
          next unless c.world

          release_notices(c) if !engaged?(combatant_of(c)) && !(@closing&.key?(c)) && !tallies[c] || now - @notices[c][:at] > NOTICE_HOLD
        end
        @notices.delete_if { |c, _| !c.world }
      end

      def finish_tally(c)
        t = tallies.delete(c)
        unless t&.anything?
          release_notices(c)
          return
        end

        (@last_summary ||= {}.compare_by_identity)[c] = t
        @last_summary.delete_if { |k, _| !k.world } if @last_summary.size > 2000
        r = reader_of(c)
        show = r.summary == "on" || (r.summary == "boss" && t.ranked)
        c.send_text(summary_text(c, t)) if show
        release_notices(c)
      end

      def last_summary(c) = @last_summary&.[](c)

      # The summary for one player, laid out in their format.
      def summary_text(c, t)
        f = @engine.presentation.format_for(c)
        span = [t.last.to_f - t.started.to_f, 0].max
        rows = [["Duration", CT.duration(span)], ["Damage dealt", CT.num(t.dealt)], ["Damage received", CT.num(t.received)]]
        rows << ["Damage absorbed", CT.num(t.absorbed)] if t.absorbed.round.positive?
        rows << ["Healing received", CT.num(t.heal_in)] if t.heal_in.round.positive?
        rows << ["Healing done", CT.num(t.heal_out)] if t.heal_out.round.positive?
        rows << ["Companions dealt", CT.num(t.companion)] if t.companion.round.positive?
        rows << ["Critical strikes", t.crits.to_s] if t.crits.positive?
        hits = t.hits + t.misses
        rows << ["Hits", "#{t.hits} of #{hits} (#{(100.0 * t.hits / hits).round}%)"] if hits.positive?
        rows << ["Defeated", t.defeated.join(", ")] unless t.defeated.empty?
        unless t.progress.empty?
          prog = t.progress.sort_by { |_, n| -n }.first(4).map { |sid, n| "#{skill_word(sid)} +#{tech_num(n.round(2))}" }
          rows << ["Skill progress", prog.join(", ")]
        end
        rew = []
        eco = @engine.respond_to?(:economy) ? @engine.economy : nil
        t.currency.each { |cur, n| rew << (eco.respond_to?(:fmt) ? YamiMUD.best_effort("summary money") { eco.fmt(cur, n) } || "#{n} #{cur}" : "#{n} #{cur}") }
        t.loot.each { |n, who| rew << "#{n} item#{n == 1 ? '' : 's'} on #{who.sub(/\A(an?|the) /i, 'the ')}" }
        rows << ["Rewards", rew.join("; ")] unless rew.empty?
        # (1.0.12) on a narrow screen, short labels: every value on the line
        # with its name
        if f.width < 60
          short = { "Damage dealt" => "Dealt", "Damage received" => "Taken", "Damage absorbed" => "Absorbed",
                    "Healing received" => "Healed", "Healing done" => "Heals given", "Companions dealt" => "Companions",
                    "Critical strikes" => "Criticals", "Skill progress" => "Progress" }
          rows = rows.map { |k, v| [short.fetch(k, k), v] }
        end
        out = [f.header(term("summary")), f.kv(rows)]
        t.contribution.last(2).each do |victim, list|
          total = list.sum { |x| x[1] }
          line = list.sort_by { |x| -x[1] }.map do |name, share, dmg, sup, held|
            pct = total.positive? ? (100.0 * share / total).round : 0
            extra = [dmg.round.positive? ? "#{CT.num(dmg)} dmg" : nil, sup.round.positive? ? "#{CT.num(sup)} support" : nil,
                     held.round.positive? ? "#{CT.num(held)} held" : nil].compact
            "#{name} #{pct}%#{extra.empty? ? '' : " (#{extra.join(', ')})"}"
          end
          out << if f.width < 60
                   "  #{f.c(:label, "Party (#{victim}):")}\n" + line.map { |l| "    #{l}" }.join("\n")
                 else
                   f.kv([["Party (#{victim})", line.join(" · ")]])
                 end
        end
        f.lines(*out)
      end

      def skill_word(id)
        st = rpg.defs.respond_to?(:stat) ? rpg.defs.stat(id.to_s) : nil
        (st&.name || id.to_s.tr("_", " ")).to_s
      rescue StandardError
        id.to_s.tr("_", " ")
      end
    end
  end
end
