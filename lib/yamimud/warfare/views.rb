# frozen_string_literal: true

module YamiMUD
  module Warfare
    # What players, GMCP and the Studio see (mixed into Warfare::System):
    # plain hashes, and the text the commands show.
    module Views
      def war_brief(w, c = nil)
        side = c && factions_of(c).filter_map { |fid| side_of(w, fid) }.first
        { "id" => w["id"], "name" => w["name"], "phase" => w["phase"], "rule" => w["rule"], "side" => side,
          "attackers" => side_factions(w, "attackers"), "defenders" => side_factions(w, "defenders"),
          "score" => w["score"].transform_values { |v| v.to_f.round(1) }, "captures" => w["captures"], "starts" => w["starts"],
          "ends_by" => w["ends_by"], "outcome" => w["outcome"], "winner" => w["winner"], "fighting" => fighting?(w),
          "territories" => w["territories"], "objectives" => Array(w["objectives"]).size }.compact
      end

      def war_view(w)
        war_brief(w).merge("objectives" => Array(w["objectives"]).filter_map { |o| (d = objective_def(o)) && objective_brief(d) },
                           "contributors" => w["contrib"].size, "declared" => w["declared"], "by" => w["by"])
      end

      def objective_brief(d)
        st = objective_state(d.id)
        { "id" => d.id, "name" => d.name, "kind" => d["kind"] || "capture_point", "room" => d["room"], "territory" => d["territory"],
          "state" => st["state"], "owner" => st["owner"], "owner_name" => st["owner"] && faction_name(st["owner"]),
          "progress" => st["progress"].to_f.round(3), "capturer" => st["capturer"], "durability" => st["durability"],
          "max_durability" => st["max"], "blocked" => st["blocked"].is_a?(String) ? st["blocked"] : nil,
          "requires" => Array(d["requires"]), "war" => war_for_objective(d.id)&.[]("id") }.compact
      end

      def objective_view(d) = objective_brief(d)

      def territory_brief(h)
        w = live_wars.find { |x| Array(x["territories"]).include?(h.id) }
        { "id" => h.id, "name" => h.name, "state" => h.state, "controller" => h.controller,
          "faction" => managed_ref(h.controller), "war" => w&.[]("id"),
          "pending" => w && w.dig("pending_territories", h.id),
          "objectives" => territory_objectives(h.id).map { |o| { "id" => o.id, "owner" => objective_state(o.id)["owner"], "state" => objective_state(o.id)["state"] } } }.compact
      end

      def faction_brief(f, detail: false)
        out = { "id" => f["id"], "name" => f["name"], "origin" => f["origin"], "type" => f["type"], "npc" => f["npc"] == true,
                "members" => f["members"].size, "leader" => f["leader"] && f.dig("members", f["leader"], "name"), "hq" => f["hq"],
                "open" => f["open"] == true, "supplies" => f["supplies"], "shortage" => !f["shortage"].nil?,
                "protected_until" => f["protected_until"], "wars" => wars_of(f["id"]).count { |w| live_war?(w) },
                "territories" => territories_held(f["id"]).map(&:id), "treasury" => treasury_balance(f["id"]) }
        return out unless detail

        out.merge("ranks" => ranks_of(f),
                  "member_list" => f["members"].map { |cid, m| m.merge("id" => cid) }.sort_by { |m| [-rank_level(f, m["rank"]), m["name"]] },
                  "applications" => f["applications"].map { |cid, a| a.merge("id" => cid) },
                  "invites" => f["invites"].map { |cid, a| a.merge("id" => cid) },
                  "announcements" => f["announcements"].last(20).reverse, "history" => f["history"].last(50).reverse,
                  "diplomacy" => diplomacy_of(f["id"]), "proposals" => proposals_for(f["id"]))
      end

      def diplomacy_of(fid)
        factions.reject { |o| o["id"] == fid }.map do |o|
          s = state_between(fid, o["id"])
          d = @state["diplomacy"][pair(fid, o["id"])]
          { "faction" => o["id"], "name" => o["name"], "state" => s, "relation" => state_def(s)["relation"],
            "until" => d&.[]("until"), "war" => live_war_between(fid, o["id"])&.[]("id") }.compact
        end
      end

      # -- text --------------------------------------------------------------------------------------

      def bar(frac, width = 20)
        n = (frac.to_f.clamp(0, 1) * width).round
        "[#{'#' * n}#{'.' * (width - n)}]"
      end

      def faction_text(f, c = nil)
        b = faction_brief(f, detail: true)
        lines = ["{bwhite}#{f['name']}{x} (#{f['id']}) - #{f['origin'] == 'player' ? 'founded by players' : 'of this world'}" \
                 "#{f['npc'] ? ', with NPCs' : ''}#{f['open'] ? ', open to join' : ''}"]
        lines << "Leader: #{b['leader'] || 'none'}   Members: #{b['members']}/#{max_members(f)}#{f['hq'] ? "   Headquarters: #{world&.room(f['hq'])&.name || f['hq']}" : ''}"
        lines << "Holds: #{b['territories'].map { |t| territories.holding(t)&.name || t }.join(', ')}" unless b["territories"].empty?
        lines << "Treasury: #{b['treasury']}" if member_of?(c, f["id"]) || staff?(c)
        unless f["supplies"].empty?
          lines << "Supplies: #{f['supplies'].map { |k, v| "#{v.floor} #{supply_name(k)}" }.join(', ')}#{f['shortage'] ? ' {red}(short){x}' : ''}"
        end
        lines << "Protected from war until #{Time.at(f['protected_until'].to_i).utc.strftime('%Y-%m-%d %H:%M')} UTC" if f["protected_until"].to_f > now
        rels = b["diplomacy"].reject { |d| d["state"] == "neutral" }
        lines << "Relations: #{rels.map { |d| "#{d['name']} #{state_def(d['state']).name.downcase}" }.join('; ')}" unless rels.empty?
        if member_of?(c, f["id"]) || staff?(c)
          lines << "Ranks: #{ranks_of(f).map { |r| "#{r['name']} (#{r['level']})" }.join(', ')}"
          unless f["announcements"].empty?
            a = f["announcements"].last
            lines << "Latest announcement (#{a['by']}): #{a['text']}"
          end
        end
        lines.join("\n")
      end

      def members_text(f)
        rows = f["members"].map { |cid, m| [m, online(cid)] }.sort_by { |m, _| [-rank_level(f, m["rank"]), m["name"]] }
        (["{bwhite}#{f['name']}: #{rows.size} member#{'s' unless rows.size == 1}{x}"] +
          rows.map { |m, c| format("  %-20s %-12s %s", m["name"], rank_def(f, m["rank"])&.[]("name") || m["rank"], c ? "{green}online{x}" : "") }).join("\n")
      end

      def war_text(w, c = nil)
        b = war_brief(w, c)
        t = now
        when_s = case w["phase"]
                 when "preparing" then "begins in #{format_hours((w['starts'].to_f - t) / 3600.0)}"
                 when "ended" then "ended (#{w['outcome']}#{w['winner'] ? ", #{side_name(w, w['winner'])}" : ''})"
                 else "#{w['phase']}, at most #{format_hours((w['ends_by'].to_f - t) / 3600.0)} more"
                 end
        lines = ["{bwhite}#{w['name']}{x} (#{w['id']}, #{rule_of(w).name}) - #{when_s}"]
        SIDES.each do |s|
          lines << format("  %-9s %-40s score %7.1f  territories %d", s, side_factions(w, s).map { |f| faction_name(f) }.join(", "),
                          w.dig("score", s).to_f, w.dig("captures", s).to_i)
        end
        objs = Array(w["objectives"]).filter_map { |o| objective_def(o) }
        lines << "  Objectives:" unless objs.empty?
        objs.each { |d| lines << "    #{objective_line(d)}" }
        lines << "  You fight for the #{b['side']}." if b["side"]
        lines.join("\n")
      end

      def objective_line(d)
        st = objective_state(d.id)
        s = format("%-22s %-11s %s", d.name, st["state"], st["owner"] ? faction_name(st["owner"]) : "nobody")
        s += " #{bar(st['progress'], 10)} #{faction_name(st['capturer'])}" if st["progress"].to_f.positive? && st["capturer"]
        s += "  structure #{st['durability']}/#{st['max']}" if st["max"].to_i.positive?
        s += "  {dim}(#{st['blocked']}){x}" if st["blocked"].is_a?(String)
        s
      end

      def contribution_text(w, c)
        r = w["contrib"][c.id] or return "You have contributed nothing to #{w['name']} yet."
        lines = ["Your contribution to #{w['name']}: #{r['total'].round(1)} points#{eligible?(w, c.id) ? ' (eligible for rewards)' : ''}"]
        r["by"].sort_by { |_, v| -v }.each { |k, v| lines << format("  %-16s %8.1f", k.tr('_', ' '), v) }
        lines.join("\n")
      end

      def rankings_text(w = nil)
        if w
          rows = rankings(w)
          return "Nobody has contributed to #{w['name']} yet." if rows.empty?

          return (["{bwhite}#{w['name']}: contribution{x}"] + rows.each_with_index.map { |r, i| format("%3d. %-20s %-10s %8.1f", i + 1, r["name"], r["side"], r["total"]) }).join("\n")
        end
        r = war_rankings
        lines = ["{bwhite}Warfare rankings{x}", "Factions:"]
        r["factions"].each_with_index { |f, i| lines << format("%3d. %-24s %3d won, %3d lost (%d wars)", i + 1, f["name"], f["wins"], f["losses"], f["wars"]) }
        lines << "Fighters:"
        r["players"].each_with_index { |p, i| lines << format("%3d. %-20s %8.1f points in %d wars, %d won", i + 1, p["name"].to_s, p["points"], p["wars"], p["wins"]) }
        lines.join("\n")
      end

      def history_text(limit = 15)
        return "No war has been fought yet." if @history.empty?

        (["{bwhite}Wars fought{x}"] + @history.last(limit).reverse.map do |h|
          winner = h["winner"] && (Array(h[h["winner"]]).map { |f| faction_name(f) }.join(", "))
          "  #{Time.at(h['ended'].to_i).utc.strftime('%Y-%m-%d')}  #{h['name']}: #{h['outcome']}#{winner ? " - #{winner}" : ''}"
        end).join("\n")
      end

      def proposals_list = @state["proposals"].values
      def finished_wars(n = 100) = @history.last(n.to_i.clamp(1, 1000)).reverse

      def stats_h
        { "enabled" => @enabled, "active" => active?, "factions" => factions.size, "wars" => live_wars.size,
          "fighting" => live_wars.count { |w| fighting?(w) }, "objectives" => (@obj_rooms || {}).values.sum(&:size),
          "units" => (@state["units"] || {}).size, "proposals" => (@state["proposals"] || {}).size, "history" => @history.size,
          "last_tick_ms" => @last_tick_ms, "ticks" => @ticks }
      end
    end
  end
end
