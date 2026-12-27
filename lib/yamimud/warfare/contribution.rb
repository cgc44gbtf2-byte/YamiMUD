# frozen_string_literal: true

module YamiMUD
  module Warfare
    # What each participant did for their side (mixed into
    # Warfare::System). Contribution is never only kills: damage dealt,
    # damage taken while defending, healing and support, captures,
    # defending objectives, deliveries, repairs, logistics, reinforcement,
    # reconnaissance and taking part in successful operations each count,
    # weighted by the war rule (or war_policy.contribution).
    #
    # Anti-farming: the same target counts at most `same_target_max` times
    # in `same_target_seconds`; each kind of contribution has diminishing
    # returns (points shrink as recent points of that kind grow past
    # `soft_cap`, which decays with `half_life`). Eligibility for rewards:
    # `min_score` points and `min_minutes` between first and last
    # contribution. A pack's war_contribution_formula may replace the
    # arithmetic.
    module Contribution
      def contribution_cfg(w)
        base = policy("contribution")
        own = w ? (rule_of(w)["contribution"] || {}) : {}
        base.merge(own) { |_, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? a.merge(b) : b }
      end

      # Battlefield kinds count only while the war is fought, and only on
      # its battlefield (its zone and objectives; anywhere with pvp zone
      # "everywhere") when where it happened is known.
      BATTLE_KINDS = %w[damage defense_damage healing support kill].freeze

      def battlefield?(w, room)
        return false unless room
        return true if rule_of(w).dig("pvp", "zone").to_s == "everywhere"

        in_war_zone?(w, room) || objectives_in(w).any? { |d| d["room"].to_s == room.id }
      end

      def contribute!(w, c, kind, amount, target: nil, room: nil)
        return 0.0 unless w && c.is_a?(Character) && live_war?(w)

        kind = kind.to_s
        kind = "custom" unless CONTRIBUTIONS.include?(kind)
        if BATTLE_KINDS.include?(kind)
          return 0.0 unless fighting?(w)
          return 0.0 if room && !battlefield?(w, room)
        end
        return 0.0 unless amount.to_f.positive?
        return 0.0 if participant_refusal(c, kind) # (1.0.26)

        side = factions_of(c).filter_map { |fid| side_of(w, fid) }.first or return 0.0
        cfg = contribution_cfg(w)
        t = now
        recent = ((@recent ||= {})[[w["id"], c.id]] ||= { "hits" => {}, "load" => {} })
        if target
          key = "#{kind}:#{target}"
          hits = (recent["hits"][key] ||= []).select { |x| t - x < cfg["same_target_seconds"].to_f }
          return 0.0 if hits.size >= cfg["same_target_max"].to_i
          recent["hits"][key] = hits << t
          recent["hits"].delete_if { |_, l| l.empty? || t - l.last > cfg["same_target_seconds"].to_f } if recent["hits"].size > 200
        end
        weight = (cfg.dig("weights", kind) || 1.0).to_f
        raw = amount.to_f * weight
        load_rec = (recent["load"][kind] ||= [0.0, t])
        decayed = load_rec[0] * (0.5**((t - load_rec[1]) / [cfg["half_life"].to_f, 1.0].max))
        cap = [cfg["soft_cap"].to_f, 1.0].max
        pts = raw / (1.0 + (decayed / cap))
        if (fid = cfg["formula"]) && (hook = @defs.hooks[:contribution_formulas][fid.to_s])
          v = guarded("war_contribution_formula #{fid}") { hook.call(kind, amount.to_f, { "weight" => weight, "recent" => decayed, "points" => pts, "war" => w["id"] }, api) }
          pts = v.to_f if v.is_a?(Numeric)
        end
        recent["load"][kind] = [decayed + raw, t]
        return 0.0 unless pts.positive?

        rec = (w["contrib"][c.id] ||= { "name" => c.name, "side" => side, "faction" => factions_of(c).find { |fid| side_of(w, fid) },
                                         "total" => 0.0, "by" => {}, "first" => t.round })
        rec["total"] = (rec["total"].to_f + pts).round(3)
        rec["by"][kind] = (rec["by"][kind].to_f + pts).round(3)
        rec["last"] = t.round
        @proto_dirty << c.id
        publish(:war_contribution, war: w["id"], character: c, kind: kind, points: pts.round(3), total: rec["total"])
        pts
      end

      # For packs and scripts (api.warfare.record_contribution): credits a
      # character in the war they fight now, under every rule above.
      # With several wars at once, the war is the one named, else the one
      # whose battlefield the character stands on; when that is still not
      # one war, nothing is credited (never the wrong war).
      def record_contribution(c, kind, amount, target: nil, war: nil)
        mine = live_wars.select { |x| factions_of(c).any? { |fid| side_of(x, fid) } }
        w = if war
              mine.find { |x| x["id"] == (war.is_a?(Hash) ? war["id"] : war.to_s) }
            elsif mine.size == 1
              mine.first
            else
              here = mine.select { |x| battlefield?(x, c.room) }
              here.size == 1 ? here.first : nil
            end
        return 0.0 unless w

        contribute!(w, c, kind, amount, target: target, room: c.room)
      end

      def contribute_presence!(w, list, kind, amount)
        list.each { |e| contribute!(w, e, kind, amount) if e.is_a?(Character) }
      end

      def eligible?(w, cid)
        rec = w["contrib"][cid] or return false
        cfg = contribution_cfg(w)
        rec["total"].to_f >= cfg["min_score"].to_f && ((rec["last"].to_f - rec["first"].to_f) / 60.0) >= cfg["min_minutes"].to_f
      end

      def rankings(w, limit = 10)
        w["contrib"].sort_by { |_, r| -r["total"].to_f }.first(limit).map { |cid, r| r.merge("id" => cid) }
      end

      # Overall standings across finished and current wars.
      def war_rankings(limit = 10)
        totals = Hash.new { |h, k| h[k] = { "points" => 0.0, "wars" => 0, "wins" => 0 } }
        @wars.each_value do |w|
          w["contrib"].each do |cid, r|
            t = totals[cid]
            t["name"] = r["name"]
            t["points"] += r["total"].to_f
            t["wars"] += 1
            t["wins"] += 1 if w["winner"] && r["side"] == w["winner"]
          end
        end
        fac = Hash.new { |h, k| h[k] = { "wins" => 0, "losses" => 0, "wars" => 0 } }
        @wars.each_value do |w|
          next if live_war?(w)

          SIDES.each do |s|
            side_factions(w, s).each do |fid|
              fac[fid]["wars"] += 1
              fac[fid]["wins"] += 1 if w["winner"] == s
              fac[fid]["losses"] += 1 if w["winner"] && w["winner"] != s
            end
          end
        end
        { "players" => totals.sort_by { |_, v| -v["points"] }.first(limit).map { |cid, v| v.merge("id" => cid, "points" => v["points"].round(1)) },
          "factions" => fac.sort_by { |_, v| [-v["wins"], v["losses"]] }.first(limit).map { |fid, v| v.merge("id" => fid, "name" => faction_name(fid)) } }
      end

      # `war scout`: looks over the war zone around you (each room once a
      # minute counts as reconnaissance).
      def scout!(c)
        room = c.room or raise ValidationError, "You are nowhere."
        mine = live_wars.select { |x| factions_of(c).any? { |fid| side_of(x, fid) } }
        w = mine.find { |x| battlefield?(x, room) } || mine.first or raise ValidationError, "You fight in no war."
        seen = []
        ([room] + room.exits.values.filter_map { |x| world.room(x.to.to_s) }).uniq.each do |r|
          pres = presence(w, r)
          objs = objectives_at(r).map { |d| "#{d.name} (#{objective_state(d.id)['state']})" }
          seen << { "room" => r.id, "name" => r.name, "attackers" => pres["attackers"].size, "defenders" => pres["defenders"].size,
                    "objectives" => objs }
        end
        last = (@scouted ||= {})[[c.id, room.id]].to_f
        if now - last >= 60
          @scouted[[c.id, room.id]] = now
          contribute!(w, c, "reconnaissance", 1.0, target: room.id) if battlefield?(w, room)
        end
        @scouted.shift while @scouted.size > 5000
        [w, seen]
      end
    end
  end
end
