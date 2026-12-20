# frozen_string_literal: true

module YamiMUD
  module Achievements
    # Achievements: what is asked, how far along someone is, earning,
    # review, rewards and revocation (mixed into Achievements::System).
    #
    # An achievement is earned once (unless repeatable, or seasonal: once
    # a season), by the character or (scope: account) by the account.
    # Its rewards are owed, part by part, to the character who earned it
    # (Settlement), from the same unit that earns it.
    #
    # A repeat counts only what was done since the last time: a baseline
    # is kept for each record criterion, by region and by period (this
    # week's baseline means nothing next week), and a repeat needs at
    # least one record criterion met again from its baseline. What a
    # reward itself moves (money, statistics, a hook's records) never
    # counts toward an achievement.
    module Progress
      # season: "any" (each season that runs) or one season's id.
      def seasonal?(adef) = !adef["season"].nil?

      # The season key an achievement can be earned under now (nil: none).
      def season_for(adef)
        cur = @state["season"] or return nil
        adef["season"] != "any" && adef["season"] != cur["id"] ? nil : cur["key"]
      end

      def repeat_spec(adef)
        r = adef["repeatable"]
        r.is_a?(Hash) ? r : nil
      end

      def holder_doc(cdoc, adef)
        return cdoc unless adef["scope"] == "account" && cdoc["account"]

        subject!("a:#{cdoc['account']}", name: cdoc["account"])
      end

      # Earned, and still counting (a seasonal one: this season).
      def current_entry(doc, adef)
        e = doc && doc.dig("ach", adef.id)
        return nil unless e && e["n"].to_i.positive?

        seasonal?(adef) && season_count(e, season_for(adef)).zero? ? nil : e
      end

      # How often a seasonal entry was earned in one season.
      def season_count(e, sk)
        return 0 unless e && sk

        ss = e["ss"]
        return ss[sk].to_i if ss.is_a?(Hash)

        e["sk"] == sk ? 1 : 0 # (saved before seasons were counted)
      end

      # The key a record criterion's baseline is kept under.
      def base_key(crit, period) = "#{crit['record']}|#{crit['region']}|#{period}|#{period_key(period)}"
      def crit_period(crit, season) = crit["period"] || (season ? "season" : "lifetime")

      def earned?(who, aid)
        adef = @defs.achievement(aid) or return false
        cdoc = who.is_a?(Hash) ? who : subject(who.is_a?(String) ? who : ckey(who))
        return false unless cdoc

        !current_entry(holder_doc(cdoc, adef), adef).nil?
      end

      def docs_of(cdoc) = [cdoc, cdoc["account"] && subject("a:#{cdoc['account']}")].compact

      # Every achievement a character has (their own and their account's): [definition, entry].
      def earned_list(cdoc)
        docs_of(cdoc).flat_map do |d|
          (d["ach"] || {}).filter_map { |aid, e| (a = @defs.achievement(aid)) && e["n"].to_i.positive? ? [a, e] : nil }
        end.uniq { |a, _| a.id }
      end

      def points_of(cdoc) = earned_list(cdoc).sum { |a, _| a["points"].to_i }

      # Whether an account's achievement counts in rankings: one of the
      # characters who earned it is eligible now. (Saved before earners
      # were kept: the last earner.) A character's own always counts for
      # them; their own eligibility is the board's business.
      def ranked_entry?(entry)
        list = Array(entry["ew"])
        list = [entry["who"]].compact if list.empty?
        list.empty? || list.any? { |k| eligible_doc?(subject(k)) }
      end

      # What a character's achievements count for on a public board.
      def ranked_earned(cdoc)
        docs_of(cdoc).flat_map do |d|
          shared = d["id"] != cdoc["id"]
          (d["ach"] || {}).filter_map do |aid, e|
            next unless (a = @defs.achievement(aid)) && e["n"].to_i.positive?
            next if shared && !ranked_entry?(e)

            [a, e]
          end
        end.uniq { |a, _| a.id }
      end

      # -- criteria --------------------------------------------------------------------------------

      # [current, target] for one criterion. c may be nil (away): what
      # needs the character there counts as not met.
      def criterion(c, cdoc, doc, crit, base: nil, season: false)
        min = crit["min"]
        if (rid = crit["record"])
          period = crit_period(crit, season)
          v = value_of(doc, rid, period, region: crit["region"])
          if base
            k = base_key(crit, period)
            if base.key?(k) then v -= base[k].to_f
            elsif period == "lifetime" && crit["region"].nil? && base[rid].is_a?(Numeric) then v -= base[rid].to_f # (saved before baselines were kept by period)
            end
          end
          [v, min || 1]
        elsif (sid = crit["stat"])
          v = c ? YamiMUD.best_effort("achievements: stat") { @engine.rpg.value(c, sid, (crit["kind"] || "natural").to_sym) }.to_f : 0
          [v, min || 1]
        elsif crit["achievements"]
          list = crit["achievements"]
          [list.count { |a| earned?(cdoc, a) }, min || list.size]
        elsif crit["points"]
          [points_of(cdoc), crit["points"]]
        elsif crit["requires"]
          ok = c && Gear::Conditions.check(@engine, c, crit["requires"], room: c.room)[0]
          [ok ? 1 : 0, 1]
        elsif (h = crit["hook"])
          r = c && (hook = @defs.hooks[:conditions][h]) ? guarded("achievement_condition #{h}") { hook.call(c, crit, api) } : nil
          r.is_a?(Array) ? [r[0].to_f, r[1].to_f] : [r == true ? 1 : 0, 1]
        elsif (tid = crit["title"])
          [docs_of(cdoc).any? { |d| live_title?(d.dig("titles", tid)) } ? 1 : 0, 1]
        elsif crit.key?("faction_rank")
          [faction_rank_met?(c || cdoc, crit) ? 1 : 0, 1]
        else
          [0, 1]
        end
      end

      # faction_rank: a rank's id, or a level (a number: that level or
      # higher), in any faction or in `faction:`.
      def faction_rank_met?(who, crit)
        w = @engine.warfare
        return false unless w.active?

        cid = who.is_a?(Hash) ? who["id"].split(":", 2).last : who.id
        want = crit["faction_rank"]
        YamiMUD.best_effort("achievements: faction rank") do
          w.factions_of(cid).any? do |fid|
            next false if crit["faction"] && crit["faction"].to_s != fid.to_s

            f = w.faction(fid)
            m = f&.dig("members", cid) or next false
            want.is_a?(Numeric) ? w.rank_def(f, m["rank"])&.[]("level").to_i >= want : m["rank"].to_s == want
          end
        end == true
      end

      def criteria_met(c, cdoc, doc, list, any: false, base: nil, season: false)
        parts = Array(list).map do |crit|
          cur, target = criterion(c, cdoc, doc, crit, base: base, season: season)
          target = 1 if target.to_f <= 0
          [crit, cur, target]
        end
        return { "done" => false, "progress" => 0.0, "parts" => [] } if parts.empty? # (nothing to meet: staff give it)

        fr = parts.map { |_, cur, target| (cur.to_f / target).clamp(0.0, 1.0) }
        done = any ? fr.any? { |x| x >= 1.0 } : fr.all? { |x| x >= 1.0 }
        { "done" => done, "progress" => done ? 1.0 : (any ? fr.max : fr.sum / fr.size), "parts" => parts }
      end

      # How far along a character is. A repeat (earned before, in this
      # season for a seasonal one) counts from its baselines, and is done
      # only when at least one record criterion is met again.
      def evaluate(c, adef, cdoc = nil)
        cdoc ||= c ? doc_for(c) : nil
        return { "done" => false, "progress" => 0.0, "parts" => [] } unless cdoc

        doc = holder_doc(cdoc, adef)
        entry = doc.dig("ach", adef.id)
        again = repeat_spec(adef) && entry && entry["n"].to_i.positive? && (!seasonal?(adef) || season_count(entry, season_for(adef)).positive?)
        r = criteria_met(c, cdoc, doc, adef["criteria"], any: adef["any"], base: again ? (repeat_base(entry, adef) || {}) : nil, season: seasonal?(adef))
        if again && r["done"] && r["parts"].none? { |crit, cur, target| crit["record"] && cur.to_f >= target.to_f && cur.to_f.positive? }
          r = r.merge("done" => false, "progress" => [r["progress"], 0.99].min) # (nothing new since the last time)
        end
        r
      end

      # A seasonal achievement keeps its baselines and its last time per
      # season ("sb", "sl"): an approval for an earlier season never moves
      # this season's.
      def repeat_base(entry, adef)
        return entry["base"] unless seasonal?(adef)

        sk = season_for(adef)
        entry.dig("sb", sk) || (entry["sk"] == sk && !entry.key?("sb") ? entry["base"] : nil)
      end

      def last_time(entry, adef, sk)
        return entry["last"] unless seasonal?(adef)

        entry.dig("sl", sk) || (entry["sk"] == sk && !entry.key?("sl") ? entry["last"] : nil)
      end

      # Entries saved before seasons were kept apart: what they say of the
      # season they were last earned in (its count, baselines and last
      # time) is moved into that season's own records before anything is
      # changed, so a later approval for another season can't erase it.
      def migrate_season_entry!(entry, adef)
        return false unless seasonal?(adef) && entry.is_a?(Hash) && (sk = entry["sk"])

        moved = false
        if !entry["ss"].is_a?(Hash) && entry["n"].to_i.positive?
          entry["ss"] = { sk => 1 }
          moved = true
        end
        if entry["last"] && !(entry["sl"].is_a?(Hash) && entry["sl"].key?(sk))
          (entry["sl"] ||= {})[sk] = entry["last"]
          moved = true
        end
        if entry["base"] && !(entry["sb"].is_a?(Hash) && entry["sb"].key?(sk))
          (entry["sb"] ||= {})[sk] = entry["base"]
          moved = true
        end
        moved
      end

      def migrate_seasons!
        @subjects.each_value do |d|
          moved = (d["ach"] || {}).count do |aid, e|
            a = @defs.achievement(aid)
            seeded = e.is_a?(Hash) && seed_earners!(e)
            (a && migrate_season_entry!(e, a)) || seeded
          end
          subject_dirty!(d) if moved.positive?
        end
      end

      # An entry saved before earners were kept knows only its last one
      # ("who"): it begins the history, so a later earner adds to it
      # rather than replacing it. Returns whether anything was added.
      def seed_earners!(entry)
        return false if entry["ew"].is_a?(Array)

        entry["ew"] = [entry["who"]].compact
        !entry["ew"].empty?
      end

      # An account's achievement changed: every character of the account,
      # here or away, and the account itself, stand where they now should.
      def account_standings!(doc)
        return unless doc && doc["id"].start_with?("a:")

        members_of(doc["id"]).each { |k| (d = subject(k)) && character_achievement_boards!(d) }
        account_boards!(doc)
      end

      # Baselines for a repeat: each record criterion's value now, by region and period.
      def baselines(doc, adef)
        season = seasonal?(adef)
        Array(adef["criteria"]).select { |cr| cr["record"] }.to_h do |cr|
          period = crit_period(cr, season)
          [base_key(cr, period), value_of(doc, cr["record"], period, region: cr["region"])]
        end
      end

      def prerequisites_met?(cdoc, adef) = Array(adef["requires"]).all? { |a| earned?(cdoc, a) }

      # Whether it could be earned again now (nil: it can; else why not).
      # sk: the season it would be earned for (a review approved after its
      # season ended counts for the season it was met in).
      def earn_refusal(cdoc, doc, adef, sk: nil)
        if seasonal?(adef)
          sk ||= season_for(adef) or return "it can only be earned in season"
        end
        e = doc.dig("ach", adef.id)
        times = seasonal?(adef) ? season_count(e, sk) : e&.[]("n").to_i
        if times.positive?
          rep = repeat_spec(adef) or return seasonal?(adef) ? "it is earned already this season" : "it is earned already"
          return "it has been earned as often as it can be#{seasonal?(adef) ? ' this season' : ''}" if rep["max"] && times >= rep["max"].to_i
          return "it was earned too recently" if rep["cooldown"] && now - last_time(e, adef, sk).to_f < rep["cooldown"].to_f
        end
        holder = @state["unique"][adef.id]
        return "someone else holds it" if adef["unique"] && holder && holder != doc["id"]

        nil
      end

      # Looks at one achievement for a character, and awards it if it is met.
      def consider!(c, adef, cdoc = nil)
        return nil unless c && adef && !adef["manual"] && !Array(adef["criteria"]).empty?

        cdoc ||= doc_for(c)
        doc = holder_doc(cdoc, adef)
        return nil if earn_refusal(cdoc, doc, adef) || denied?(cdoc, adef)
        return nil unless prerequisites_met?(cdoc, adef)

        r = evaluate(c, adef, cdoc)
        unless r["done"]
          progress_news(c, adef, r)
          return nil
        end
        return nil if adef["unique"] && cdoc["x"] # (staff and test characters take no unique feat from players)

        adef["review"] ? pending!(c, cdoc, doc, adef) : earn!(c, adef)
      end

      # Staff denied it: for good, or (a seasonal one) for that season.
      # Kept with its holder: an account's denial holds for every
      # character of the account (and a character's own, from before, still counts).
      def denied?(cdoc, adef)
        sk = seasonal?(adef) ? season_for(adef) : nil
        [holder_doc(cdoc, adef), cdoc].uniq.any? do |d|
          v = d.dig("denied", adef.id)
          next false if v.nil?
          next true unless sk || seasonal?(adef)

          v.is_a?(Hash) ? v.key?(sk.to_s) : v == sk
        end
      end

      def clear_denial!(d, adef, sk)
        v = d.dig("denied", adef.id) or return
        if sk && v.is_a?(Hash)
          v.delete(sk)
          d["denied"].delete(adef.id) if v.empty?
        elsif !sk || v == sk
          d["denied"].delete(adef.id)
        end
        subject_dirty!(d)
      end

      # Everything a character could have earned by now (login, the tick, a staff check).
      def check!(c)
        return unless active? && c.is_a?(Character)

        cdoc = doc_for(c)
        @defs.all(:achievement).each_value { |a| guarded("achievement #{a.id}") { consider!(c, a, cdoc) } }
        guarded("titles of #{c.name}") { titles_check!(c) }
      end

      def progress_news(c, adef, r)
        return if adef["secret"] || adef["hidden"]

        step = (r["progress"] * 4).floor # (quarters: news, not noise)
        seen = (@progress_seen[c.id] ||= {})
        return if seen[adef.id] == step

        first = !seen.key?(adef.id)
        seen[adef.id] = step
        return if first || step.zero?

        publish(:achievement_progress, character: c, achievement: adef.id, progress: r["progress"].round(3))
        gmcp(c, "Achievements.Progress", { "id" => adef.id, "name" => adef.name, "progress" => r["progress"].round(3) })
      end

      # -- earning ---------------------------------------------------------------------------------

      # Awards an achievement. c: the character (there or not: then `cdoc`
      # is their document, and rewards wait for them). by: staff, a script
      # or the Studio (skips review and, with force, prerequisites).
      # Returns the entry, or nil when it can't be earned (again).
      def earn!(c, adef, by: nil, note: nil, force: false, cdoc: nil, season: nil)
        active!
        cdoc ||= doc_for(c)
        doc = holder_doc(cdoc, adef)
        why = earn_refusal(cdoc, doc, adef, sk: season)
        if why || !(force || prerequisites_met?(cdoc, adef))
          raise ValidationError, "#{cdoc['name']} can't be given #{adef.name}: #{why || 'what it requires is not earned'}." if by

          return nil
        end
        sk = seasonal?(adef) ? (season || season_for(adef)) : nil
        entry = nil
        first = false
        got = []
        unit(doc, cdoc) do
          entry = (doc["ach"][adef.id] ||= { "n" => 0, "t" => now.round })
          migrate_season_entry!(entry, adef)
          # (who earned it, each of them: what an account's achievement counts for in rankings follows who earned it)
          seed_earners!(entry)
          entry["ew"] << cdoc["id"] unless entry["ew"].include?(cdoc["id"])
          entry["ew"].shift while entry["ew"].size > 20
          if sk
            ss = (entry["ss"] ||= {})
            ss[sk] = ss[sk].to_i + 1
            ss.shift while ss.size > 50
            # (an old season's approval counts for that season, not this one)
            entry["sk"] = sk if sk == season_for(adef) || entry["sk"].nil?
          else
            entry.delete("sk")
          end
          entry["n"] = entry["n"].to_i + 1
          current = sk.nil? || sk == season_for(adef)
          entry["last"] = now.round if current || entry["last"].nil?
          entry["who"] = cdoc["id"]
          entry["by"] = actor_ref(by) if by
          entry["note"] = note.to_s[0, 300] if note && !note.to_s.empty?
          if sk
            # (this season's own: its baselines and its last time; another season's are left alone)
            (entry["sl"] ||= {})[sk] = now.round
            (entry["sb"] ||= {})[sk] = baselines(doc, adef) if repeat_spec(adef) && current
            %w[sl sb].each { |k| entry[k].shift while entry[k] && entry[k].size > 50 }
          elsif repeat_spec(adef)
            entry["base"] = baselines(doc, adef)
          end
          [cdoc, doc].uniq.each { |d| clear_denial!(d, adef, sk) }
          @state["pending"].reject! { |p| p["subject"] == doc["id"] && p["achievement"] == adef.id && p["sk"] == sk }
          rec = { "subject" => cdoc["id"], "name" => cdoc["name"], "t" => now.round }
          if adef["unique"]
            @state["unique"][adef.id] = doc["id"]
            hall!("unique", cdoc, "#{adef.name}", ref: "achievement:#{adef.id}")
          end
          if adef["first"] && !@state["firsts"].key?(adef.id) && !cdoc["x"]
            @state["firsts"][adef.id] = rec
            first = true
            hall!("first", cdoc, "First to earn #{adef.name}", ref: "achievement:#{adef.id}")
          end
          hall!("feat", cdoc, adef.name, ref: "achievement:#{adef.id}", note: note) if adef["hall"] && !adef["unique"] && entry["n"] == 1
          subject_dirty!(doc)
          state_dirty!
          # (owed to the character who earned it, and given now if they are here)
          ops = schedule_rewards!(cdoc, adef, doc, entry)
          got = quiet_in_combat(c) { deliver_owed!(c, cdoc, only: ops) } if c && ckey(c) == cdoc["id"]
          audit!(:achievement_granted, by: by, subject: cdoc["id"], achievement: adef.id, note: note) if by
          publish(:achievement_earned, character: c, subject: cdoc["id"], achievement: adef.id, times: entry["n"], points: adef["points"].to_i,
                                       first: first, by: by)
        end
        @stats[:awards] += 1
        guarded("account standings") { account_standings!(doc) }
        quiet_in_combat(c) { after_earned(c, cdoc, adef, entry, got, first) }
        entry
      end

      # (1.0.12) What earning says (titles given, rewards, the
      # announcement) waits while the character is in a fight, and comes
      # after it, in order: never lost, never in the middle of a boss's
      # telegraph. Out of a fight: at once, as before.
      def quiet_in_combat(c)
        cb = @engine.combat
        return yield unless c.is_a?(Character) && cb.respond_to?(:hold_notices) && cb.enabled? &&
                            YamiMUD.best_effort("achievements: in combat") { cb.engaged?(c) }

        result = nil
        held = c.deferring_text { result = yield }
        cb.hold_notices(c, held)
        result
      end

      def after_earned(c, cdoc, adef, entry, got, first)
        if c
          announce_earned(c, adef, entry, got, first)
          gmcp(c, "Achievements.Earned", achievement_view(adef, c, cdoc).merge("rewards" => got, "first" => first))
          guarded("achievement boards") { sample!(c, only: "achievements") }
          dependents(adef.id).each { |a| guarded("achievement #{a.id}") { consider!(c, a, cdoc) } }
          guarded("titles of #{c.name}") { titles_check!(c) }
        end
      end

      # Achievements that ask for another (as a requirement or a criterion), or for points.
      def dependents(aid)
        if @dependents_version != @defs.version
          @dependents_version = @defs.version
          @dependents = Hash.new { |h, k| h[k] = [] }
          @points_dependents = []
          @defs.all(:achievement).each_value do |a|
            (Array(a["requires"]) + Array(a["criteria"]).flat_map { |cr| Array(cr["achievements"]) }).uniq.each { |x| @dependents[x] << a }
            @points_dependents << a if Array(a["criteria"]).any? { |cr| cr["points"] }
          end
        end
        (@dependents[aid] + @points_dependents).uniq.reject { |a| a.id == aid }
      end

      def announce_earned(c, adef, entry, got, first)
        level = adef["announce"] || policy("announce")
        return if level == "none"

        # (a secret stays between them and the world's records; someone who keeps their standings hidden isn't cried abroad)
        level = "self" if adef["secret"]
        level = "room" if level == "world" && subject(ckey(c))&.[]("priv")

        again = entry["n"].to_i > 1 ? " {dim}(#{entry['n']} times){x}" : ""
        pts = adef["points"].to_i.positive? ? " {dim}(#{adef['points']} point#{'s' unless adef['points'].to_i == 1}){x}" : ""
        lines = ["{byellow}Achievement earned:{x} {bwhite}#{adef.name}{x}#{pts}#{again}"]
        lines << "  #{adef['text'] || adef['description']}" if adef["text"] || adef["description"]
        lines << "  {yellow}You are the first to earn it.{x}" if first
        lines << "  You receive: #{got.join(', ')}." unless got.empty?
        tell(c, lines.join("\n"))
        return if level == "self"

        text = "{yellow}#{c.name} has earned #{adef.name}#{first ? ', before anyone else' : ''}.{x}"
        others = level == "world" ? world.players.select(&:online?) : (c.room ? c.room.characters : [])
        others.each { |o| tell(o, text) unless o.equal?(c) }
      end

      # -- review ----------------------------------------------------------------------------------

      # A review remembers the season it was met in: approved later, it
      # counts for that season; meanwhile the next season may raise its own.
      def pending!(c, cdoc, doc, adef)
        sk = seasonal?(adef) ? season_for(adef) : nil
        return :pending if @state["pending"].any? { |p| p["subject"] == doc["id"] && p["achievement"] == adef.id && p["sk"] == sk }

        @state["pending"] << { "id" => next_id("r"), "subject" => doc["id"], "character" => cdoc["id"], "name" => cdoc["name"],
                               "achievement" => adef.id, "t" => now.round, "sk" => sk }.compact
        state_dirty!
        publish(:achievement_pending, character: c, subject: cdoc["id"], achievement: adef.id)
        tell(c, "{yellow}#{adef.name}: what it asks is done. Staff will review it.{x}") unless adef["secret"]
        :pending
      end

      def pending = @state["pending"]

      def pending_entry!(id)
        @state["pending"].find { |p| p["id"] == id.to_s } or raise ValidationError, "Nothing awaits review under #{id}."
      end

      def approve!(by, id, note: nil)
        staff!(by)
        p = pending_entry!(id)
        adef = @defs.achievement(p["achievement"]) or raise ValidationError, "#{p['achievement']} is no longer defined."
        cdoc = subject(p["character"]) or raise ValidationError, "#{p['name']} is gone."
        c = world.find(cdoc["id"].split(":", 2).last)
        c = nil unless c.is_a?(Character)
        entry = earn!(c, adef, by: by, note: note, force: true, cdoc: cdoc, season: p["sk"])
        @state["pending"].delete(p)
        state_dirty!
        entry
      end

      def deny!(by, id, note: nil)
        staff!(by)
        p = pending_entry!(id)
        @state["pending"].delete(p)
        # (with the achievement's holder: an account's denial holds for all its characters)
        if (h = subject(p["subject"]) || subject(p["character"]))
          if p["sk"]
            prev = h.dig("denied", p["achievement"])
            map = prev.is_a?(Hash) ? prev : (prev.is_a?(String) ? { prev => now.round } : {})
            map[p["sk"]] = now.round
            (h["denied"] ||= {})[p["achievement"]] = map
          else
            (h["denied"] ||= {})[p["achievement"]] = now.round
          end
          subject_dirty!(h)
        end
        state_dirty!
        audit!(:achievement_denied, by: by, subject: p["character"], achievement: p["achievement"], note: note)
        true
      end

      # Staff give an achievement (manual ones, roleplay and world-level
      # feats, or any other: prerequisites and review are theirs to waive).
      def grant_achievement!(by, who, adef, note: nil)
        staff!(by)
        c = who.is_a?(Character) ? who : nil
        cdoc = c ? doc_for(c) : who
        raise ValidationError, "There is nobody by that name." unless cdoc.is_a?(Hash)

        earn!(c, adef, by: by, note: note, force: true, cdoc: cdoc)
      end

      # Takes an achievement back: the entry, a world-first or unique claim
      # and its place in the hall, and the titles it gave (never one that
      # is permanent). Money, items and the rest that was paid stay.
      def revoke_achievement!(by, who, adef, note: nil)
        staff!(by)
        c = who.is_a?(Character) ? who : nil
        cdoc = c ? doc_for(c) : who
        raise ValidationError, "There is nobody by that name." unless cdoc.is_a?(Hash)

        doc = holder_doc(cdoc, adef)
        raise ValidationError, "#{cdoc['name']} has not earned #{adef.name}." unless doc.dig("ach", adef.id)

        c ||= world.find(cdoc["id"].split(":", 2).last).then { |x| x.is_a?(Character) ? x : nil }
        # (everyone it rewarded: its earner, and for an account's, whichever characters were owed its rewards, here or away)
        recipients = ([cdoc] + recipients_of(doc, adef.id)).uniq
        holders = (recipients + recipients.flat_map { |r| docs_of(r) } + [doc]).uniq
        mine = recipients.map { |r| r["id"] }
        unit(*holders) do
          doc["ach"].delete(adef.id)
          @state["unique"].delete(adef.id) if @state["unique"][adef.id] == doc["id"]
          @state["firsts"].delete(adef.id) if mine.include?(@state.dig("firsts", adef.id, "subject"))
          @state["hall"].reject! { |h| h["ref"] == "achievement:#{adef.id}" && mine.include?(h["subject"]) }
          holders.each do |d|
            (d["titles"] || {}).select { |_, t| t["from"] == "achievement:#{adef.id}" }.each_key do |tid|
              tdef = @defs.title(tid)
              next if tdef && tdef["permanent"]

              remove_title!(d["id"].start_with?("c:") ? online_character(d) : nil, d, d["id"].start_with?("c:") ? d : cdoc, tid, why: "revoked")
            end
          end
          # (titles still owed are not given; those taken back are owed again if it is earned again; the rest stays given)
          revoke_title_rewards!(doc, adef.id, recipients)
          subject_dirty!(doc)
          state_dirty!
          audit!(:achievement_revoked, by: by, subject: cdoc["id"], achievement: adef.id, note: note)
          publish(:achievement_revoked, character: c, subject: cdoc["id"], achievement: adef.id, by: by)
        end
        tell(c, "{yellow}#{adef.name} has been taken from your achievements.{x}") if c
        guarded("achievement boards") { sample!(c, only: "achievements") } if c
        guarded("account standings") { account_standings!(doc) }
        true
      end

      def unlocked?(c, id) = Array(subject(ckey(c))&.[]("unlocks")).include?(id.to_s)
      def cosmetic?(c, id) = Array(subject(ckey(c))&.[]("cosmetics")).include?(id.to_s)
    end
  end
end
