# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Formal wars (mixed into Warfare::System).
    #
    # A war is fought under a war rule (a warfare model from a pack or a
    # record): who may declare it and what it costs, how long sides prepare,
    # when fighting happens (continuously, or in scheduled windows), who may
    # join, how it is won, surrendered or ends by itself, what player
    # against player rules apply, and its rewards and consequences.
    #
    # Phases: preparing -> active <-> paused (outside the schedule) -> ended.
    # Two sides, attackers and defenders, each led by the faction that
    # declared or was declared on; allies join a side (their diplomacy with
    # its leader must allow it). The war zone is its territories; its
    # objectives are those in the zone (or the rule's own list).
    module Wars
      LIVE = %w[declared preparing active paused].freeze

      def wars = @wars.values
      def war(id) = @wars[id.to_s]
      def live_war?(w) = w && LIVE.include?(w["phase"])
      def live_wars = @wars.values.select { |w| live_war?(w) }
      def fighting?(w) = w && w["phase"] == "active"
      def wars_of(fid) = @wars.values.select { |w| side_of(w, fid) }
      def side_of(w, fid) = SIDES.find { |s| Array(w.dig("sides", s, "factions")).include?(fid.to_s) }
      def other_side(side) = side == "attackers" ? "defenders" : (side == "defenders" ? "attackers" : nil)
      def side_factions(w, side) = Array(w.dig("sides", side, "factions"))
      def side_name(w, side) = faction_name(w.dig("sides", side, "leader"))
      def rule_of(w) = @defs.rule(w["rule"]) || Def.new(:rule, w["rule"].to_s, RULE_DEFAULTS)

      def live_war_between(a, b)
        live_wars.find do |w|
          sa = side_of(w, a)
          sb = side_of(w, b)
          sa && sb && sa != sb
        end
      end

      def war!(word)
        w = word.to_s.strip
        war(w) || live_wars.find { |x| x["name"].downcase.include?(w.downcase) } || raise(ValidationError, "There is no war #{w}.")
      end

      # Whether two characters (or NPCs) are enemies in a war that is being
      # fought now.
      def enemies?(a, b)
        fa = sides_of_actor(a)
        fb = sides_of_actor(b)
        return false if fa.empty? || fb.empty?

        fa.any? { |x| fb.any? { |y| (w = live_war_between(x, y)) && fighting?(w) } }
      end

      def sides_of_actor(e)
        return (@tick_sides[e.id] ||= sides_of_actor_now(e)) if @tick_sides && e.respond_to?(:id)

        sides_of_actor_now(e)
      end

      def sides_of_actor_now(e)
        case e
        when Character then factions_of(e)
        when Mobile
          f = YamiMUD.best_effort("warfare: npc faction") { @engine.gameplay&.factions&.npc_faction(e) }
          u = @state["units"][e.id]
          [u&.[]("faction"), f].compact.map(&:to_s).uniq.select { |x| managed?(x) }
        else []
        end
      end

      def default_rule
        @defs.rule(policy("default_rule")) || @defs.all(:rule).values.min_by { |r| [r["order"].to_i, r.id] } ||
          Def.new(:rule, "default", RULE_DEFAULTS)
      end

      # -- declaring ------------------------------------------------------------------------------

      def declare_refusal(f, target, rule)
        return "That is #{f['name']} itself." if f["id"] == target["id"]
        return "#{f['name']} is already at war with #{target['name']}." if live_war_between(f["id"], target["id"])

        if (until_t = @state["cooldowns"][pair(f['id'], target['id'])].to_f) > now
          return "#{f['name']} and #{target['name']} fought too recently (again in #{((until_t - now) / 3600.0).ceil} h)."
        end
        cur = state_between(f["id"], target["id"])
        from = Array(rule.dig("declare", "from") || RULE_DEFAULTS.dig("declare", "from")).map(&:to_s)
        unless from.include?(cur)
          return "Between #{f['name']} and #{target['name']}: #{state_def(cur).name.downcase}. That has to end first " \
                 "(only #{from.map { |x| state_def(x).name.downcase }.join(', ')} may lead to war)."
        end
        return "#{target['name']} is under new-faction protection." if target["protected_until"].to_f > now

        max = protection("max_wars").to_i
        return "#{f['name']} fights #{max} wars already." if max.positive? && wars_of(f["id"]).count { |w| live_war?(w) } >= max
        return "#{target['name']} is already fighting #{max} wars." if max.positive? && wars_of(target["id"]).count { |w| live_war?(w) } >= max

        need = (rule.dig("declare", "min_members") || 1).to_i
        return "#{f['name']} needs #{need} members to declare war." if f["members"].size < need && !f["npc"]

        ratio = protection("max_size_ratio").to_f
        if ratio.positive? && target["members"].size.positive? && f["members"].size > ratio * target["members"].size
          return "#{target['name']} is too small for #{f['name']} to make war on."
        end
        max_active = rule.dig("declare", "max_active").to_i
        return "#{rule.name}: too many wars of this kind already." if max_active.positive? && live_wars.count { |w| w["rule"] == rule.id } >= max_active

        hook_refusal(:protections, f, target, "declare")
      end

      def declare!(by, f, target, rule_word = nil, territories: nil)
        active!
        may!(by, f, "declare_war")
        rule = rule_word.to_s.empty? ? default_rule : (@defs.find(:rule, rule_word) || raise(ValidationError, "There is no kind of war called #{rule_word}."))
        why = declare_refusal(f, target, rule)
        raise ValidationError, why if why

        zone = war_zone(rule, target, territories)
        id = next_id("w")
        cost = rule.dig("declare", "cost")
        if cost
          if rule.dig("declare", "treasury") == false
            pay!(by, cost, "war_declaration", op: "warfare:declare:#{id}", meta: { "war" => id })
          else
            pay_from_treasury!(f["id"], cost, "war_declaration", op: "warfare:declare:#{id}", meta: { "war" => id })
          end
        end
        prep = rule["preparation_hours"].to_f
        starts = now + (prep * 3600)
        w = { "id" => id, "rule" => rule.id, "name" => "#{f['name']} against #{target['name']}", "declared" => now.round,
              "by" => by.is_a?(Character) ? by.name : by.to_s, "phase" => prep.positive? ? "preparing" : "active",
              "starts" => starts.round, "ends_by" => (starts + (rule["max_hours"].to_f * 3600)).round,
              "sides" => { "attackers" => { "leader" => f["id"], "factions" => [f["id"]] },
                           "defenders" => { "leader" => target["id"], "factions" => [target["id"]] } },
              "territories" => zone, "objectives" => free_objectives(war_objectives(rule, zone)), "score" => { "attackers" => 0.0, "defenders" => 0.0 },
              "captures" => { "attackers" => 0, "defenders" => 0 }, "contrib" => {}, "log" => [] }
        @wars[id] = w
        f["protected_until"] = now.round if f["protected_until"].to_f > now # declaring ends your own protection
        set_state!(f["id"], target["id"], "at_war", by: by, war: id)
        war_history!(w, "declared", by: w["by"], rule: rule.id)
        audit!(:war_declared, by: by, faction: f["id"], other: target["id"], war: id, rule: rule.id)
        publish(:war_declared, war: id, attackers: f["id"], defenders: target["id"], rule: rule.id, by: by, starts: w["starts"])
        announce_war(w, "{red}#{f['name']} declares war on #{target['name']}!{x}#{prep.positive? ? " Fighting begins in #{format_hours(prep)}." : ''}")
        publish(:war_started, war: id) if w["phase"] == "active"
        refresh_war_protocols(w)
        w
      end

      def war_zone(rule, target, given)
        list = Array(given).map(&:to_s) + Array(rule["territories"]).map(&:to_s)
        list += territories_held(target["id"]).map(&:id) if list.empty?
        list.uniq.select { |t| territories.holding(t) }
      end

      # An objective is fought over in one war at a time: one already in
      # play in another war stays that war's.
      def free_objectives(ids) = ids.reject { |o| live_wars.any? { |x| Array(x["objectives"]).include?(o) } }

      def war_objectives(rule, zone)
        ids = Array(rule["objectives"]).map(&:to_s)
        return ids.select { |o| @defs.objective(o) } unless ids.empty?

        # (with the structures registered at run time that stand in the zone)
        (@defs.all(:objective).values + structure_defs).select { |o| o["territory"] && zone.include?(o["territory"]) }.map(&:id)
      end

      # An ally takes a side: its diplomacy with that side's leader must
      # allow joining wars, and the rule must allow allies.
      def join_war!(by, f, w, side = nil)
        active!
        raise ValidationError, "That war is over." unless live_war?(w)
        raise ValidationError, "#{f['name']} already fights in it." if side_of(w, f["id"])

        may!(by, f, "declare_war")
        rule = rule_of(w)
        part = rule["participation"] || {}
        raise ValidationError, "This war admits no allies." if part["allies"] == false

        side ||= SIDES.find { |s| state_flag?(f["id"], w.dig("sides", s, "leader"), "joins_wars") }
        raise ValidationError, "#{f['name']} has no alliance with either side." unless side && state_flag?(f["id"], w.dig("sides", side, "leader"), "joins_wars")

        max = (part["max_allies"] || 3).to_i
        raise ValidationError, "That side has as many allies as this war allows." if side_factions(w, side).size - 1 >= max

        why = ally_join_refusal(f, w, side, rule)
        raise ValidationError, why if why

        foes = side_factions(w, other_side(side))
        w["sides"][side]["factions"] << f["id"]
        f["protected_until"] = now.round if f["protected_until"].to_f > now # (joining a war ends your own protection)
        foes.each { |foe| set_state!(f["id"], foe, "at_war", by: by, war: w["id"]) }
        war_history!(w, "joined", faction: f["id"], side: side)
        audit!(:war_joined, by: by, faction: f["id"], war: w["id"], side: side)
        publish(:war_joined, war: w["id"], faction: f["id"], side: side, by: by)
        announce_war(w, "#{f['name']} joins the war on the side of #{side_name(w, side)}.")
        refresh_war_protocols(w)
        w
      end

      # Why a faction may not join a side: the limits and protections of a
      # declaration apply to every foe on the other side (treaties, the
      # pair's cooldown, the number of wars, the foe's protection, a
      # pack's protections), and nobody fights beside a faction it is at
      # war with.
      def ally_join_refusal(f, w, side, rule)
        max = protection("max_wars").to_i
        return "#{f['name']} fights #{max} wars already." if max.positive? && wars_of(f["id"]).count { |x| live_war?(x) } >= max

        from = Array(rule.dig("declare", "from") || RULE_DEFAULTS.dig("declare", "from")).map(&:to_s)
        side_factions(w, other_side(side)).each do |foe|
          if (x = live_war_between(f["id"], foe))
            return "#{f['name']} already fights #{faction_name(foe)} (#{x['name']})."
          end
          cur = state_between(f["id"], foe)
          unless from.include?(cur)
            return "Between #{f['name']} and #{faction_name(foe)}: #{state_def(cur).name.downcase}. That has to end first."
          end
          if (until_t = @state["cooldowns"][pair(f['id'], foe)].to_f) > now
            return "#{f['name']} and #{faction_name(foe)} fought too recently (again in #{((until_t - now) / 3600.0).ceil} h)."
          end
          return "#{faction_name(foe)} is under new-faction protection." if faction(foe)&.[]("protected_until").to_f > now
          if (why = hook_refusal(:protections, f, faction(foe), "join"))
            return why
          end
        end
        side_factions(w, side).each do |friend|
          if (x = live_war_between(f["id"], friend))
            return "#{f['name']} is at war with #{faction_name(friend)} (#{x['name']}): it can't fight beside it."
          end
        end
        nil
      end

      def surrender!(by, f, w)
        raise ValidationError, "That war is over." unless live_war?(w)

        side = side_of(w, f["id"]) or raise ValidationError, "#{f['name']} doesn't fight in that war."
        may!(by, f, "surrender")
        rule = rule_of(w)
        raise ValidationError, "This kind of war can't be surrendered." if rule.dig("surrender", "allowed") == false

        after = rule.dig("surrender", "after_hours").to_f
        raise ValidationError, "Surrender is possible #{format_hours(after)} into the war." if now < w["declared"].to_f + (after * 3600)

        if (cost = rule.dig("surrender", "cost"))
          pay_between!(f["id"], w.dig("sides", other_side(side), "leader"), cost, op: "warfare:surrender:#{w['id']}:#{f['id']}")
        end
        if w.dig("sides", side, "leader") == f["id"]
          end_war!(w, outcome: "surrender", winner: other_side(side), why: "#{f['name']} surrendered", by: by)
        else
          w["sides"][side]["factions"].delete(f["id"])
          side_factions(w, other_side(side)).each do |foe|
            next if live_war_between(f["id"], foe) # (still at war elsewhere: no peace from this one)

            set_state!(f["id"], foe, peace_state(rule), by: by, hours: rule.dig("peace", "hours"))
          end
          war_history!(w, "withdrew", faction: f["id"])
          publish(:war_surrendered, war: w["id"], faction: f["id"], by: by, whole_side: false)
        end
        w
      end

      def peace_state(rule) = (rule.dig("peace", "state") || "ceasefire").to_s

      # -- running ---------------------------------------------------------------------------------

      # In a scheduled war: whether now is inside a fighting window.
      def in_window?(rule, t = now)
        sched = rule["schedule"]
        return true if sched.nil? || sched == "continuous"

        tm = Time.at(t).utc
        mins = (tm.hour * 60) + tm.min
        Array(sched["windows"]).any? do |win|
          days = Array(win["days"] || (0..6).to_a)
          from = hm(win["from"])
          to = hm(win["to"])
          if from <= to
            days.include?(tm.wday) && mins >= from && mins < to
          else # past midnight
            (days.include?(tm.wday) && mins >= from) || (days.include?((tm.wday - 1) % 7) && mins < to)
          end
        end
      end

      def hm(s) = s.to_s.split(":").then { |h, m| (h.to_i * 60) + m.to_i }

      def war_tick!(w)
        rule = rule_of(w)
        t = now
        if w["phase"] == "preparing" && t >= w["starts"].to_f
          set_phase!(w, "active")
          publish(:war_started, war: w["id"])
          announce_war(w, "{red}The war between #{side_name(w, 'attackers')} and #{side_name(w, 'defenders')} begins.{x}")
        end
        if %w[active paused].include?(w["phase"])
          want = in_window?(rule, t) ? "active" : "paused"
          set_phase!(w, want) unless w["phase"] == want
        end
        return end_war!(w, outcome: "expired", winner: leading_side(w), why: "its time ran out") if t >= w["ends_by"].to_f

        if (side = victory_side(w, rule))
          return end_war!(w, outcome: side == :draw ? "draw" : "victory", winner: side == :draw ? nil : side, why: "victory conditions met")
        end
        nil
      end

      def set_phase!(w, phase)
        from = w["phase"]
        w["phase"] = phase
        war_history!(w, "phase", from: from, to: phase)
        publish(:war_phase_changed, war: w["id"], from: from, to: phase)
        refresh_war_protocols(w)
      end

      def leading_side(w)
        a = w.dig("score", "attackers").to_f
        d = w.dig("score", "defenders").to_f
        return nil if (a - d).abs < 0.001

        a > d ? "attackers" : "defenders"
      end

      # Score, objectives held, territories taken, or a pack's condition.
      def victory_side(w, rule)
        v = rule["victory"] || {}
        if (hid = v["condition"]) && (hook = @defs.hooks[:victory_conditions][hid.to_s])
          r = guarded("war_victory_condition #{hid}") { hook.call(war_view(w), api) }
          return r.to_s == "draw" ? :draw : r.to_s if r && (SIDES.include?(r.to_s) || r.to_s == "draw")
        end
        if (score = v["score"].to_f).positive?
          SIDES.each { |s| return s if w.dig("score", s).to_f >= score }
        end
        if (need = v["objectives"])
          objs = Array(w["objectives"])
          unless objs.empty?
            SIDES.each do |s|
              held = objs.count { |o| side_factions(w, s).include?(objective_state(o)["owner"].to_s) }
              target = need.to_s == "all" ? objs.size : need.to_i
              held_for = v["hold_minutes"].to_f * 60
              next unless target.positive? && held >= target

              since = (w["holding"] ||= {})[s] ||= now.round
              war_dirty!(w)
              return s if now - since >= held_for
            end
            w["holding"]&.clear
          end
        end
        if (need = v["territories"].to_i).positive?
          SIDES.each { |s| return s if w.dig("captures", s).to_i >= need }
        end
        nil
      end

      # Ends a war: diplomacy turns to the peace state, a cooldown starts,
      # rewards and consequences follow (each at most once), NPC forces
      # stand down, and the war goes into history.
      def end_war!(w, outcome:, winner:, why: nil, by: nil, peace_state: nil, peace_hours: nil)
        return w unless live_war?(w)

        war_unit(w) { close_war!(w, outcome: outcome, winner: winner, why: why, by: by, peace_state: peace_state, peace_hours: peace_hours) }
        finish_war!(w, outcome: outcome, winner: winner, why: why, by: by)
      end

      # Ending a war, part one: the war's own state (its phase and outcome,
      # the pair cooldowns, the factions' diplomacy, its objectives). Run
      # inside war_unit, so it happens whole or not at all.
      def close_war!(w, outcome:, winner:, why: nil, by: nil, peace_state: nil, peace_hours: nil)
        rule = rule_of(w)
        w["phase"] = "ended"
        w["outcome"] = outcome.to_s
        w["winner"] = winner
        w["ended"] = now.round
        w["why"] = why
        state = peace_state || peace_state(rule)
        hours = peace_hours || rule.dig("peace", "hours")
        cool = (rule.dig("declare", "cooldown_hours") || protection("declare_cooldown_hours")).to_f
        side_factions(w, "attackers").each do |a|
          side_factions(w, "defenders").each do |d|
            @state["cooldowns"][pair(a, d)] = (now + (cool * 3600)).round
            if (other = live_war_between(a, d))
              # (still fighting each other in another war: that war's state stands)
              @state["diplomacy"][pair(a, d)]["war"] = other["id"] if @state["diplomacy"][pair(a, d)]
              next
            end
            set_state!(a, d, state, by: by || "war end", hours: hours)
          end
        end
        release_objectives!(w)
        w
      end

      # Part two, once the war has ended for good: its history, the
      # settlement (which keeps and retries its own failures), standing
      # down its forces, the archive and the news.
      def finish_war!(w, outcome:, winner:, why: nil, by: nil)
        war_history!(w, "ended", outcome: outcome, winner: winner, why: why)
        audit!(:war_ended, by: by, war: w["id"], outcome: outcome, winner: winner)
        settle_war!(w)
        stand_down!(w)
        archive_war!(w)
        state_dirty!
        war_dirty!(w)
        publish(:war_ended, war: w["id"], outcome: outcome, winner: winner, winners: winner ? side_factions(w, winner) : [],
                            losers: winner ? side_factions(w, other_side(winner)) : [], why: why)
        announce_war(w, "{yellow}The war between #{side_name(w, 'attackers')} and #{side_name(w, 'defenders')} is over: " \
                        "#{winner ? "#{side_name(w, winner)} #{outcome == 'surrender' ? 'accepts the surrender' : 'wins'}" : outcome}.{x}")
        refresh_war_protocols(w)
        w
      end

      # Runs a change to a war (if any) and the warfare state as one unit: if it
      # fails part way, the war, the cooldowns, the diplomacy and the
      # objectives are put back as they were, and the news it would have
      # given (audit, events, faction history) is dropped. Given only once
      # the whole unit has succeeded.
      def war_unit(w = nil)
        keys = %w[cooldowns diplomacy objectives]
        snap = Gear.deep_copy([w, keys.to_h { |k| [k, @state[k]] }])
        outer = @deferred
        @deferred = []
        begin
          yield
        rescue Exception # rubocop:disable Lint/RescueException
          @deferred = outer
          w&.replace(snap[0])
          keys.each { |k| snap[1][k] ? (@state[k] ||= {}).replace(snap[1][k]) : @state.delete(k) }
          state_dirty!
          war_dirty!(w) if w
          raise
        end
        done = @deferred
        @deferred = outer
        done.each { |blk| after_commit(&blk) }
        w
      end

      # Runs now, or once the enclosing war_unit has succeeded.
      def after_commit(&blk)
        @deferred ? @deferred << blk : blk.call
      end

      def announce_war(w, text)
        return unless policy("announce")

        (side_factions(w, "attackers") + side_factions(w, "defenders")).uniq.each { |fid| (f = faction(fid)) && tell_members(f, text) }
      end

      def war_summary(w)
        { "id" => w["id"], "name" => w["name"], "rule" => w["rule"], "declared" => w["declared"], "ended" => w["ended"],
          "outcome" => w["outcome"], "winner" => w["winner"], "attackers" => side_factions(w, "attackers"),
          "defenders" => side_factions(w, "defenders"), "score" => w["score"], "captures" => w["captures"],
          "contributors" => w["contrib"].size,
          "top" => w["contrib"].sort_by { |_, c| -c["total"].to_f }.first(5).map { |cid, c| { "id" => cid, "name" => c["name"], "total" => c["total"].round(1) } } }
      end

      def format_hours(h)
        h = h.to_f
        h >= 48 ? "#{(h / 24).round} days" : (h >= 1 ? "#{h.round(1)} hours" : "#{(h * 60).round} minutes")
      end
    end
  end
end
