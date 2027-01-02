# frozen_string_literal: true

module YamiMUD
  module Presentation
    class Score
      # The engine's sections. Each reads what its system already
      # keeps (the same calls 'stats', 'resources', 'equipment', 'wallet'
      # and the rest make), changes nothing, and is left out when its system
      # is off or there is nothing to show. A pack replaces any of them by
      # id, or adds rows to one with `extends:`.
      module Builtin
        module_function

        def sections
          @sections ||= [
            Section.new(id: "identity", title: "Identity", priority: 0, default: true, command: "who",
                        standard: method(:identity), compact: method(:identity_compact)),
            Section.new(id: "vitals", title: "Vitals", priority: 10, default: true, command: "resources",
                        visible: ->(v) { v.system?(:rpg) && v.engine.rpg.resources? }, standard: method(:vitals),
                        compact: method(:vitals_compact), detailed: method(:vitals_detailed)),
            Section.new(id: "stats", title: "Statistics", priority: 20, default: true, command: "stats",
                        visible: ->(v) { v.system?(:rpg) && v.engine.rpg.sheet(v.char).to_a.any? }, standard: method(:stats),
                        compact: method(:stats_compact), detailed: method(:stats_detailed)),
            Section.new(id: "combat", title: "Combat", priority: 40, default: true, command: "combat",
                        visible: ->(v) { v.system?(:combat) }, standard: method(:combat), compact: method(:combat_compact),
                        detailed: method(:combat_detailed)),
            Section.new(id: "progression", title: "Progression", priority: 50, default: true, command: "skills",
                        visible: ->(v) { v.system?(:rpg) && v.engine.rpg.skills? }, standard: method(:progression),
                        compact: method(:progression_compact), detailed: method(:progression_detailed)),
            Section.new(id: "equipment", title: "Equipment", priority: 60, default: true, command: "equipment",
                        visible: ->(v) { v.system?(:gear) }, standard: method(:equipment), compact: method(:equipment_compact),
                        detailed: method(:equipment_detailed)),
            Section.new(id: "companion", title: "Companions, mounts and vehicles", priority: 70, default: true, command: "companions",
                        standard: method(:companion), compact: method(:companion_compact)),
            Section.new(id: "reputation", title: "Reputation", priority: 80, default: false, command: "reputation",
                        standard: method(:reputation)),
            Section.new(id: "economy", title: "Money", priority: 90, default: false, command: "wallet",
                        visible: ->(v) { v.system?(:economy) }, standard: method(:economy), compact: method(:economy_compact)),
            Section.new(id: "property", title: "Property", priority: 95, default: false, command: "property",
                        standard: method(:property))
          ].freeze
        end

        # -- identity -----------------------------------------------------------------

        def title_of(v)
          a = v.engine.respond_to?(:achievements) ? v.engine.achievements : nil
          return nil unless a && (!a.respond_to?(:active?) || a.active?)

          t = a.equipped_title(v.char) or return nil
          a.title_text(t)
        rescue StandardError
          nil
        end

        def location(v)
          room = v.char.room or return nil
          name = ANSI.strip(room.name.to_s)
          t = v.engine.respond_to?(:territory) && v.engine.territory
          h = t && t.respond_to?(:innermost) ? t.innermost(room) : nil
          h ? "#{name} #{v.dim("(#{ANSI.strip(t.territory_line(h))})")}" : name
        rescue StandardError
          room&.name.to_s
        end

        def form(v)
          return nil unless v.system?(:combat)

          ph = v.engine.combat.transformation_phrase(v.char)
          ph && !ph.to_s.empty? ? ph.to_s : nil
        rescue StandardError
          nil
        end

        # Thresholds the character is in ("Winded"), injuries, or "well".
        def condition(v)
          bits = []
          if v.system?(:rpg) && v.engine.rpg.resources?
            bits += v.engine.rpg.thresholds_of(v.char).map { |_, th| th.name.to_s }
          end
          inj = live_injuries(v)
          bits << "#{inj.size} #{inj.size == 1 ? 'injury' : 'injuries'}" unless inj.empty?
          bits.empty? ? v.good("well") : v.warn(bits.uniq.join(", "))
        end

        def memberships(v)
          w = v.engine.respond_to?(:warfare) && v.engine.warfare
          return [] unless w && w.respond_to?(:factions_of)

          w.factions_of(v.char).filter_map do |fid|
            f = w.faction(fid) or next
            m = w.membership(v.char, f)
            rank = m.is_a?(Hash) ? m["rank"] : nil
            rank ? "#{f['name']} (#{rank})" : f["name"].to_s
          end
        rescue StandardError
          []
        end

        def identity(v)
          [["Location", location(v)], ["Factions", memberships(v).join(", ").then { |s| s.empty? ? nil : s }],
           ["Form", form(v)], ["Condition", condition(v)]]
        end

        def identity_compact(v) = ["#{location(v)}  ·  #{ANSI.strip(condition(v))}"]

        # -- vitals ------------------------------------------------------------------

        # (a pack may leave some out, to tell them in a section of its own)
        def resource_rows(v)
          skip = Array(v.config["skip"]).map(&:to_s)
          v.engine.rpg.resource_sheet(v.char).to_a.reject { |r| skip.include?(r["id"].to_s) }
        end

        def vitals(v, detailed: false)
          l = v.engine.rpg
          resource_rows(v).map do |r|
            d = l.defs.resource(r["id"])
            extra = []
            per = r.dig("regen", "per_second").to_f
            extra << v.dim("#{per.positive? ? '+' : ''}#{v.num(per * 60)}/min") unless per.zero?
            extra << v.dim("#{v.num(r['reserved'])} reserved") if r["reserved"].to_f.positive?
            names = Array(r["thresholds"]).filter_map { |t| d.thresholds.find { |x| x.id == t }&.name }
            extra << v.warn(names.join(", ")) unless names.empty?
            # (health, stamina and energy in their own colours, as in the HUD)
            role = Theme::ROLES.key?(r["id"].to_s) ? r["id"].to_s : nil
            role = :bad if role && r["value"].to_f < r["max"].to_f * 0.33
            value = "#{v.bar(r['value'], r['max'], role: role)} #{v.dim(v.pct(r['value'], r['max']))}"
            value = "#{value}  #{extra.join('  ')}" unless extra.empty?
            [d.name, value]
          end
        end

        def vitals_detailed(v) = vitals(v, detailed: true)

        def vitals_compact(v)
          l = v.engine.rpg
          [resource_rows(v).map { |r| "#{l.defs.resource(r['id']).abbrev} #{v.num(r['value'])}/#{v.num(r['max'])}" }.join("  ")]
        end

        # -- statistics -----------------------------------------------------------------

        def stat_rows(v) = v.engine.rpg.sheet(v.char).to_a

        # Two to a line: name, effective value, rank; a modified one shows
        # by how much.
        def stats(v)
          rows = stat_rows(v)
          cells = rows.map do |r|
            # effective and rank; natural and the modifiers' sum when they differ
            mods = r["effective"].to_f - r["natural"].to_f
            val = "#{v.num(r['effective'])} #{v.dim(r['effective_rank'])}".strip
            val += " #{v.dim('(')}#{v.num(r['natural'])} #{v.signed(mods)}#{v.dim(')')}" if mods.abs > 1e-9
            [r["name"].to_s, val]
          end
          return cells if v.f.sr? || v.f.width < 60

          w1 = cells.map { |a, _| a.size }.max.to_i
          w2 = cells.map { |_, b| ANSI.visible_length(b) }.max.to_i
          cells.each_slice(2).map do |pair|
            pair.map { |a, b| "#{v.f.c(:label, a.ljust(w1))}  #{b}#{' ' * (w2 - ANSI.visible_length(b))}" }.join("    ").rstrip
          end
        end

        def stats_compact(v) = [stat_rows(v).map { |r| "#{r['abbrev']} #{v.num(r['effective'])}" }.join("  ")]

        # Natural, effective, rank, and where each change comes from.
        def stats_detailed(v)
          out = []
          stat_rows(v).each do |r|
            mods = r["effective"].to_f - r["natural"].to_f
            line = "#{v.num(r['effective'])} #{r['effective_rank']}".strip
            line += v.dim(" (natural #{v.num(r['natural'])}#{mods.abs > 1e-9 ? ", #{ANSI.strip(v.signed(mods))}" : ''})")
            out << [r["name"].to_s, line]
            Array(r["modifiers"]).each do |m|
              from = Sources.label(v.engine, m["source"], entity: v.char, modifier_id: m["id"]) rescue m["source"].to_s
              what = m["op"] == "add" ? ANSI.strip(v.signed(m["value"].to_f)) : "#{m['op']} #{v.num(m['value'])}"
              left = m["expires_in"] ? " (#{m['expires_in'].to_i}s left)" : ""
              out << ["", v.dim("#{what} from #{ANSI.escape(from.to_s)}#{left}")]
            end
          end
          out
        end

        # -- combat ------------------------------------------------------------------

        # Read without tidying anything away (the combat system prunes
        # expired entries itself, when it next looks).
        def live_injuries(v)
          return [] unless v.system?(:combat) && v.char.respond_to?(:combat_data?) && v.char.combat_data?

          now = Time.now.to_f
          Array(v.char.combat_data["inj"]).select { |i| i["heal"].nil? || i["heal"].to_f > now }
        rescue StandardError
          []
        end

        def live_states(v)
          return [] unless v.char.respond_to?(:combat_data?) && v.char.combat_data?

          now = Time.now.to_f
          (v.char.combat_data["st"] || {}).filter_map do |sid, (until_t, _)|
            next if until_t && until_t.to_f <= now

            d = v.engine.combat.defs.state(sid) or next
            [d, until_t ? (until_t.to_f - now) : nil]
          end
        rescue StandardError
          []
        end

        def opponent(v)
          c = v.engine.combat
          cb = c.combatant_of(v.char)
          list = c.opponents(cb)
          list.empty? ? nil : list.map(&:name).first(3).join(", ")
        rescue StandardError
          nil
        end

        def weapons(v)
          return [] unless v.system?(:combat)

          c = v.engine.combat
          Array(c.wielded_weapons(c.combatant_of(v.char))).map(&:name)
        rescue StandardError
          []
        end

        def ranks(v)
          return [] unless v.system?(:gear)

          v.engine.gear.rank_lines(v.char).map { |x| ANSI.strip(x).sub(/\s+score .*\z/, "") }
        rescue StandardError
          []
        end

        def autotech_line(v)
          at = v.engine.respond_to?(:autotech) ? v.engine.autotech : nil
          return nil unless at && v.engine.respond_to?(:shortcuts) && v.engine.shortcuts.enabled?

          d = at.data(v.char)
          n = Array(d["entries"]).size
          return nil if n.zero? && !d["on"]

          state = d["on"] ? v.good("on") : v.dim("off")
          "#{state}, #{n} #{n == 1 ? 'technique' : 'techniques'}#{d['profile'] ? " (rotation #{d['profile']})" : ''}"
        rescue StandardError
          nil
        end

        def combat(v)
          foe = opponent(v)
          buffs, debuffs = live_states(v).partition { |d, _| %w[buff transformation].include?(v.engine.combat.send(:state_kind, d).to_s) }
          inj = live_injuries(v)
          w = weapons(v)
          [["Status", foe ? v.warn("fighting #{foe}") : "not fighting"],
           ["Primary", w[0]], ["Secondary", w[1]],
           ["Effects", buffs.map { |d, _| d.name }.join(", ").then { |s| s.empty? ? nil : v.good(s) }],
           ["Afflictions", debuffs.map { |d, _| d.name }.join(", ").then { |s| s.empty? ? nil : v.warn(s) }],
           ["Injuries", inj.empty? ? nil : v.warn("#{inj.size}: #{inj.map { |i| injury_name(v, i) }.uniq.join(', ')}")],
           ["AutoTech", autotech_line(v)]]
        end

        def injury_name(v, i)
          d = v.engine.combat.defs.get(:injury, i["type"].to_s) rescue nil
          n = d&.name || i["type"].to_s.tr("_", " ")
          i["part"] ? "#{n} (#{v.engine.combat.part_name(v.char, i['part'])})" : n
        rescue StandardError
          i["type"].to_s
        end

        def combat_compact(v)
          foe = opponent(v)
          at = autotech_line(v)
          [[foe ? "fighting #{foe}" : "not fighting", weapons(v).first, at && "autotech #{ANSI.strip(at)}"].compact.join("  ·  ")]
        end

        def combat_detailed(v)
          out = combat(v).reject { |r| %w[Effects Afflictions].include?(r[0]) }
          live_states(v).each do |d, left|
            out << ["", "#{d.name}#{left ? v.dim(" (#{left.ceil}s left)") : ''}"]
          end
          at = v.engine.respond_to?(:autotech) ? v.engine.autotech : nil
          if at && (entries = Array(at.data(v.char)["entries"])).any?
            entries.each_with_index do |e, i|
              d = v.engine.combat.defs.get(:action, e["id"].to_s) or next
              out << [i.zero? ? "Rotation" : "", "#{i + 1}. #{d.name}#{e['enabled'] == false ? v.dim(' (disabled)') : ''}"]
            end
          end
          out
        end

        # -- progression ---------------------------------------------------------------

        def skill_rows(v)
          l = v.engine.rpg
          cats = l.defs.categories
          l.skill_ids(v.char).filter_map do |id|
            st = l.defs.skill(id) or next
            lv = l.skill_level(v.char, id)
            [st, lv, cats[st.category]&.name || st.category.to_s.capitalize]
          end
        end

        def skill_value(v, lv)
          nxt = lv["next_at"] ? v.dim(" next at #{v.num(lv['next_at'])}") : ""
          "#{lv['rank'] || v.num(lv['value'])} #{v.bar(lv['value'], lv['cap'], size: 10)}#{nxt}"
        end

        # The best few, then how many more; techniques known.
        def progression(v)
          rows = skill_rows(v).sort_by { |_, lv, _| -lv["value"].to_f }
          out = rows.first(6).map { |st, lv, _| [st.name, skill_value(v, lv)] }
          out << ["", v.dim("and #{rows.size - 6} more: 'score progression'")] if rows.size > 6
          out << ["Techniques", "#{technique_count(v)} known"] if technique_count(v).positive?
          out
        end

        def technique_count(v)
          v.engine.rpg.known_techniques(v.char).size
        rescue StandardError
          0
        end

        def progression_compact(v)
          rows = skill_rows(v)
          best = rows.max_by { |_, lv, _| lv["value"].to_f }
          ["#{rows.size} skill#{'s' unless rows.size == 1}#{best ? ", best #{best[0].name} (#{best[1]['rank']})" : ''}, #{technique_count(v)} techniques"]
        end

        # Every skill under its category, with progress to the next rank.
        def progression_detailed(v)
          out = []
          skill_rows(v).group_by { |_, _, c| c }.sort_by { |c, _| c.to_s }.each do |cat, list|
            out << v.f.c(:subheading, cat.to_s)
            list.sort_by { |st, _, _| st.name }.each { |st, lv, _| out << [st.name, skill_value(v, lv)] }
          end
          out << ["Techniques", "#{technique_count(v)} known"]
          out
        end

        # -- equipment ---------------------------------------------------------------

        def sets(v)
          v.engine.gear.active_sets(v.char).map do |sid, i|
            d = v.engine.gear.defs.get(:set, sid.to_s) rescue nil
            name = d&.name || sid.to_s.tr("_", " ")
            have = i["count"] || i["pieces"]
            total = d && d["pieces"] ? Array(d["pieces"]).size : nil
            have && total ? "#{name} #{have}/#{total}" : name
          end
        rescue StandardError
          []
        end

        def worn(v) = v.engine.gear.worn_items(v.char).keys

        def condition_of_gear(v)
          views = worn(v).map { |i| v.engine.gear.view(i) }.select { |x| x.max_durability.to_f.positive? }
          return nil if views.empty?

          low = views.select { |x| x.durability_pct < 50 }
          avg = (views.sum(&:durability_pct) / views.size).round
          low.empty? ? "#{avg}%" : "#{avg}%, #{v.warn("#{low.size} worn down")}"
        rescue StandardError
          nil
        end

        def load(v)
          e = v.engine.gear.encumbrance(v.char)
          cap = e["capacity"].to_f
          return nil unless cap.positive?

          state = e["state_name"].to_s
          "#{v.num(e['weight'])} / #{v.num(cap)}#{state.empty? || state == 'Unencumbered' ? '' : "  #{v.warn(state)}"}"
        rescue StandardError
          nil
        end

        def equipment(v)
          w = weapons(v)
          # (the weapons in hand are under Combat; the full list under 'score equipment')
          [["Weapons", v.detailed? && !w.empty? ? w.join(", ") : nil], ["Sets", sets(v).join(", ").then { |s| s.empty? ? nil : s }],
           *ranks(v).map { |r| r.split(":", 2).then { |a, b| [a.to_s.strip, b.to_s.strip] } },
           ["Condition", condition_of_gear(v)], ["Load", load(v)]]
        end

        def equipment_compact(v) = ["#{worn(v).size} item#{'s' unless worn(v).size == 1} worn#{(s = sets(v)).empty? ? '' : ", #{s.join(', ')}"}"]

        def equipment_detailed(v)
          out = equipment(v)
          # config items: false leaves the worn list to 'equipment'
          return out if (v.config || {})["items"] == false

          worn(v).sort_by(&:name).each do |i|
            x = v.engine.gear.view(i)
            cond = x.max_durability.to_f.positive? ? v.dim(" #{x.durability_pct.round}%") : ""
            out << ["", "#{ANSI.strip(i.name)}#{cond}"]
          end
          out
        end

        # -- companions, mounts, vehicles ------------------------------------------------

        def companions(v)
          cs = v.engine.respond_to?(:companions) ? v.engine.companions : nil
          return [] unless cs && (!cs.respond_to?(:enabled?) || cs.enabled?)

          cs.companions_of(v.char)
        rescue StandardError
          []
        end

        def companion_line(v, c)
          cs = v.engine.companions
          bits = ["level #{cs.level(c)}"]
          bits << "bond #{cs.bond(c).round}"
          bits << cs.mode(c).to_s
          form = cs.cd(c)["form"] || cs.cd(c)["evo"]
          bits << "form #{form.to_s.tr('_', ' ')}" if form
          hp = v.system?(:rpg) ? v.engine.rpg.resource_value(c, :health) : nil
          max = v.system?(:rpg) ? v.engine.rpg.resource_max(c, :health) : nil
          bits << "health #{v.pct(hp, max)}" if hp && max
          bits.join(" · ")
        rescue StandardError
          ""
        end

        def ride(v)
          vs = v.engine.respond_to?(:vehicles) ? v.engine.vehicles : nil
          return nil unless vs && vs.respond_to?(:vehicle_of)

          vs.vehicle_of(v.char)
        rescue StandardError
          nil
        end

        def ride_line(v, r)
          bits = []
          if v.system?(:rpg) && v.engine.rpg.block(r)
            v.engine.rpg.resource_sheet(r).to_a.first(3).each do |row|
              bits << "#{v.engine.rpg.defs.resource(row['id']).name.downcase} #{v.pct(row['value'], row['max'])}"
            end
          end
          bits.join(" · ")
        rescue StandardError
          ""
        end

        def companion(v)
          rows = companions(v).map { |c| [ANSI.strip(c.name).sub(/\A./, &:upcase), companion_line(v, c)] }
          if (r = ride(v))
            noun = (v.engine.vehicles.noun(r) rescue "vehicle").to_s.capitalize
            rows << [noun, "#{ANSI.strip(r.name)}#{(l = ride_line(v, r)).empty? ? '' : " · #{l}"}"]
          end
          rows.empty? ? nil : rows
        end

        def companion_compact(v)
          list = companions(v)
          r = ride(v)
          return nil if list.empty? && r.nil?

          [[*list.map { |c| ANSI.strip(c.name) }, r && "riding #{ANSI.strip(r.name)}"].compact.join(", ")]
        end

        # -- reputation ---------------------------------------------------------------

        def reputation(v)
          g = v.engine.respond_to?(:gameplay) ? v.engine.gameplay : nil
          f = g&.factions
          known = f ? f.all.to_h { |e| [e.id, e] } : {}
          rows = v.char.reputation.keys.sort.filter_map do |id|
            s = v.char.standing(id)
            next if s.zero?

            e = known[id]
            rank = e && f.rank(e, s)
            [e&.name || id.to_s.tr("_", " ").capitalize, "#{s}#{rank ? " #{v.dim(rank)}" : ''}"]
          end
          m = memberships(v)
          rows << ["Member of", m.join(", ")] unless m.empty?
          a = v.engine.respond_to?(:achievements) ? v.engine.achievements : nil
          held = a && a.respond_to?(:held_titles) ? a.held_titles(v.char).map { |t, _| a.title_text(t) } : []
          rows << ["Titles", held.join(", ")] unless held.empty?
          rows.empty? ? nil : rows
        rescue StandardError
          nil
        end

        # -- money --------------------------------------------------------------------

        def economy(v)
          d = v.engine.economy.wallet_payload(v.char)
          rows = []
          purse = Array(d["currencies"]).map { |c| c["text"] }.join(", ")
          rows << ["Purse", purse.empty? ? "empty" : purse]
          Array(d["accounts"]).each do |a|
            bal = a["balances"].values.map { |x| x["text"] }.join(", ")
            rows << [a["name"].to_s, "#{bal.empty? ? '0' : bal}#{a['frozen'] ? v.warn(' (frozen)') : ''}"]
          end
          rows
        rescue StandardError
          nil
        end

        def economy_compact(v)
          d = v.engine.economy.wallet_payload(v.char)
          [Array(d["currencies"]).map { |c| c["text"] }.join(", ").then { |s| s.empty? ? "empty purse" : s }]
        rescue StandardError
          nil
        end

        # -- property -----------------------------------------------------------------

        def property(v)
          rows = []
          ps = v.engine.respond_to?(:property) ? v.engine.property : nil
          if ps && ps.respond_to?(:owned_by)
            mine = ps.owned_by("c:#{v.char.name.downcase}") | ps.owned_by(v.char.id)
            rows << ["Properties", mine.map(&:name).join(", ")] unless mine.empty?
          end
          t = v.engine.respond_to?(:territory) ? v.engine.territory : nil
          if t && t.respond_to?(:held_by)
            held = (t.held_by("c:#{v.char.name.downcase}") | t.held_by(v.char.id))
            rows << ["Territories", held.map(&:name).join(", ")] unless held.empty?
          end
          rows.empty? ? nil : rows
        rescue StandardError
          nil
        end
      end
    end
  end
end
