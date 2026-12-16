# frozen_string_literal: true

module YamiMUD
  module Achievements
    # What players, GMCP and the Studio see (mixed into
    # Achievements::System). Nothing here changes anything.
    module Views
      def fmt_for(c) = @engine.presentation.format_for(c.respond_to?(:session) && c.session ? c.session : c)

      def num(v)
        f = v.to_f
        return f.round(2).to_s unless f == f.round

        s = f.round.abs.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
        f.negative? ? "-#{s}" : s
      end

      def date(t) = t ? Time.at(t.to_f).utc.strftime("%Y-%m-%d") : "-"

      # Whether an achievement is listed for someone at all (a secret one
      # only once earned), and whether its details are (a hidden one's
      # name shows, the rest doesn't, until earned).
      def listed?(adef, entry, staff: false) = staff || entry || !adef["secret"]
      def revealed?(adef, entry, staff: false) = staff || entry || !(adef["hidden"] || adef["secret"])

      def criterion_text(crit)
        min = crit["min"]
        per = crit["period"] && crit["period"] != "lifetime" ? " (#{crit['period']})" : ""
        at = crit["region"] ? " in #{crit['region'].tr('_', ' ')}" : ""
        if crit["name"] then crit["name"].to_s
        elsif crit["record"] then "#{@defs.record(crit['record'])&.name || crit['record']}: #{num(min || 1)}#{at}#{per}"
        elsif crit["stat"]
          "#{YamiMUD.best_effort('achievements: stat name') { @engine.rpg.defs.stat(crit['stat'])&.name } || crit['stat']} #{num(min || 1)}" \
          "#{crit['kind'] == 'effective' ? '' : ' (natural)'}"
        elsif crit["achievements"] then "Earn #{crit['achievements'].map { |a| @defs.achievement(a)&.name || a }.join(', ')}"
        elsif crit["points"] then "#{num(crit['points'])} achievement points"
        elsif crit["requires"] then Gear::Conditions.describe(crit["requires"]).to_s
        elsif crit["hook"] then crit["hook"].tr("_", " ").capitalize
        elsif crit["title"] then "Hold the title #{title_text(@defs.title(crit['title']))}"
        elsif crit.key?("faction_rank") then "Faction rank #{crit['faction_rank']}#{crit['faction'] ? " in #{crit['faction']}" : ''}"
        else "?"
        end
      end

      def rewards_text(r)
        return [] unless r

        out = Array(r["titles"]).map { |t| "title: #{title_text(@defs.title(t))}" }
        (r["currency"] || {}).each { |cur, n| out << (YamiMUD.best_effort("achievements: money") { eco.fmt(cur == "default" ? eco.default_currency(nil) : cur, n.to_i) } || "#{n} #{cur}") }
        Array(r["items"]).each { |i| out << "#{i['count'] > 1 ? "#{i['count']} x " : ''}#{world&.prototype(i['item'])&.[]('name') || i['item']}" }
        (r["reputation"] || {}).each { |f, n| out << "#{n.positive? ? '+' : ''}#{n.to_i} standing with #{f.tr('_', ' ')}" }
        (r["stats"] || {}).each { |s, n| out << "#{n.positive? ? '+' : ''}#{n} #{s.tr('_', ' ')}" }
        %w[recipes companions cosmetics unlocks].each { |k| Array(r[k]).each { |x| out << "#{k.chomp('s')}: #{x.tr('_', ' ')}" } }
        Array(r["hooks"]).each { |h| out << h.tr("_", " ") }
        out
      end

      # One achievement as data, for a viewer (c may be nil: the definition alone).
      def achievement_view(adef, c = nil, cdoc = nil, staff: false)
        cdoc ||= c && doc_for(c)
        doc = cdoc && holder_doc(cdoc, adef)
        entry = doc && current_entry(doc, adef)
        ever = doc&.dig("ach", adef.id)
        open = revealed?(adef, entry, staff: staff)
        out = { "id" => adef.id, "name" => adef.name, "category" => adef["category"], "points" => adef["points"].to_i,
                "earned" => !entry.nil?, "times" => ever ? ever["n"].to_i : 0, "t" => entry && entry["last"], "hidden" => !open,
                "scope" => adef["scope"], "seasonal" => seasonal?(adef), "repeatable" => !repeat_spec(adef).nil?, "unique" => adef["unique"] == true,
                "review" => adef["review"] == true || adef["manual"] == true }
        return out.merge("description" => "This one is found, not told.") unless open

        out["description"] = adef["description"]
        out["rewards"] = rewards_text(adef["rewards"])
        out["first"] = @state["firsts"][adef.id]&.slice("name", "t")
        out["holder"] = subject(@state["unique"][adef.id])&.[]("name") if adef["unique"] && @state["unique"][adef.id]
        if cdoc
          r = evaluate(c, adef, cdoc)
          out["progress"] = entry && !repeat_spec(adef) ? 1.0 : r["progress"].round(3)
          out["criteria"] = r["parts"].map { |crit, cur, target| { "text" => criterion_text(crit), "current" => [cur, target].min, "target" => target } }
          out["pending"] = @state["pending"].any? { |p| p["subject"] == doc["id"] && p["achievement"] == adef.id }
        else
          out["criteria"] = Array(adef["criteria"]).map { |crit| { "text" => criterion_text(crit) } }
        end
        out
      end

      def achievements_for(c, staff: false)
        cdoc = doc_for(c)
        @defs.sorted(:achievement).filter_map do |a|
          v = achievement_view(a, c, cdoc, staff: staff)
          listed?(a, v["earned"] || v["times"].positive? ? true : nil, staff: staff) ? v : nil
        end
      end

      def summary_view(c, cdoc = doc_for(c))
        list = earned_list(cdoc)
        { "points" => list.sum { |a, _| a["points"].to_i }, "earned" => list.size,
          "total" => @defs.all(:achievement).values.count { |a| !a["secret"] }, "title" => equipped_title(c)&.id,
          "name" => decorated_name(c, color: false), "season" => @state.dig("season", "name") }
      end

      def title_view(tdef, entry = nil)
        { "id" => tdef.id, "name" => tdef.name, "text" => title_text(tdef), "position" => tdef["position"], "kind" => tdef["kind"],
          "rarity" => tdef["rarity"], "description" => tdef["description"], "effects" => Array(tdef["effects"]).size,
          "until" => entry && entry["until"], "from" => entry && entry["from"], "since" => entry && entry["t"] }.compact
      end

      # A character's records as rows: [definition, lifetime, this week, this month, this season].
      def records_for(cdoc, category: nil, own: true)
        @defs.sorted(:record).filter_map do |r|
          next if r["visibility"] == "hidden" || (!own && r["visibility"] != "public")
          next if category && r["category"].to_s != category.to_s

          [r, value_of(cdoc, r.id), value_of(cdoc, r.id, "weekly"), value_of(cdoc, r.id, "monthly"), value_of(cdoc, r.id, "season")]
        end
      end

      # -- screens ---------------------------------------------------------------------------------

      def bar_line(f, v) = f.bar((v["progress"].to_f * 100).round, 100, size: 12)

      def show_achievements(c, mode = nil, staff: false)
        f = fmt_for(c)
        all = achievements_for(c, staff: staff)
        done = all.select { |v| v["earned"] }
        sum = summary_view(c)
        mode = mode.to_s.downcase.strip
        cat = mode.empty? ? nil : @defs.find(:category, mode)
        lines = [f.header("Achievements", "#{num(sum['points'])} points, #{done.size} of #{all.size}")]
        case
        when mode == "completed" || mode == "earned"
          return f.lines(lines.first, "  None yet.") if done.empty?

          rows = done.sort_by { |v| -v["t"].to_i }.map { |v| [v["name"], v["points"].zero? ? "" : v["points"].to_s, date(v["t"]), v["times"] > 1 ? "x#{v['times']}" : ""] }
          lines << f.table(rows, headers: %w[Achievement Points Earned] + [""])
        when mode == "progress"
          going = all.reject { |v| v["earned"] || v["hidden"] || v["review"] && v["criteria"].to_a.empty? }.sort_by { |v| -v["progress"].to_f }
          return f.lines(lines.first, "  Nothing is under way.") if going.empty?

          lines << f.table(going.map { |v| [v["name"], bar_line(f, v), "#{(v['progress'].to_f * 100).floor}%"] }, headers: ["Achievement", "Progress", ""])
        when cat
          list = all.select { |v| v["category"] == cat.id }
          lines << f.subheader(cat.name)
          lines << f.table(list.map { |v| [v["earned"] ? f.c(:good, v["name"]) : v["name"], v["points"].zero? ? "" : v["points"].to_s, v["earned"] ? "earned #{date(v['t'])}" : (v["hidden"] ? "hidden" : "#{(v['progress'].to_f * 100).floor}%")] },
                           headers: ["Achievement", "Points", ""])
        when !mode.empty?
          raise ValidationError, "There is no achievement category called #{mode}. ('#{command_name('achievement')} <name>' shows one achievement.)"
        else
          cats = @defs.sorted(:category).filter_map do |k|
            list = all.select { |v| v["category"] == k.id }
            list.empty? ? nil : [k.name, "#{list.count { |v| v['earned'] }} of #{list.size}", k["description"].to_s]
          end
          other = all.select { |v| v["category"].nil? || !@defs.get(:category, v["category"]) }
          cats << ["Other", "#{other.count { |v| v['earned'] }} of #{other.size}", ""] unless other.empty?
          lines << f.table(cats, headers: %w[Category Earned] + [""]) unless cats.empty?
          recent = done.sort_by { |v| -v["t"].to_i }.first(3)
          lines << f.section("Latest", recent.map { |v| "  #{v['name']} (#{date(v['t'])})" }) unless recent.empty?
          near = all.reject { |v| v["earned"] || v["hidden"] || v["progress"].to_f <= 0 }.sort_by { |v| -v["progress"].to_f }.first(3)
          lines << f.section("Closest", near.map { |v| "  #{v['name']}: #{(v['progress'].to_f * 100).floor}%" }) unless near.empty?
          lines << "  Season: #{@state['season']['name']}#{@state['season']['ends'] ? " (until #{date(@state['season']['ends'])})" : ''}" if @state["season"]
          lines << f.hint("#{command_name('achievements')} completed | progress | <category>;  #{command_name('achievement')} <name>")
        end
        f.lines(*lines.compact)
      end

      def show_achievement(c, adef, staff: false)
        f = fmt_for(c)
        v = achievement_view(adef, c, nil, staff: staff)
        raise ValidationError, "There is no achievement called that." unless listed?(adef, v["earned"] || v["times"].positive? ? true : nil, staff: staff)

        tags = [v["points"].positive? ? "#{v['points']} points" : nil, v["scope"] == "account" ? "account-wide" : nil,
                v["seasonal"] ? "seasonal" : nil, v["repeatable"] ? "repeatable" : nil, v["unique"] ? "unique" : nil,
                v["review"] ? "staff-reviewed" : nil].compact
        lines = [f.header(v["name"], tags.join(", ")), "  #{v['description']}"]
        unless v["hidden"]
          rows = v["criteria"].to_a.map { |cr| [cr["text"], cr["target"] && cr["target"] > 1 ? "#{num(cr['current'])} / #{num(cr['target'])}" : (cr["current"].to_f >= cr["target"].to_f ? "done" : "")] }
          lines << f.table(rows) unless rows.empty?
          lines << "  Rewards: #{v['rewards'].join(', ')}" unless v["rewards"].to_a.empty?
          lines << "  First earned by #{v['first']['name']} (#{date(v['first']['t'])})." if v["first"]
          lines << "  Held by #{v['holder']}." if v["holder"]
        end
        state = if v["earned"] then "Earned #{date(v['t'])}#{v['times'] > 1 ? ", #{v['times']} times" : ''}."
                elsif v["pending"] then "Awaiting staff review."
                elsif v["hidden"] then nil
                else "#{(v['progress'].to_f * 100).floor}% #{bar_line(f, v)}"
                end
        lines << "  #{state}" if state
        f.lines(*lines)
      end

      def show_titles(c, all: false)
        f = fmt_for(c)
        held = held_titles(c)
        worn = equipped_title(c)
        lines = [f.header("Titles", decorated_name(c))]
        if all
          rows = @defs.sorted(:title).filter_map do |t|
            mine = held.any? { |h, _| h.id == t.id }
            next if !mine && t["visibility"] != "public"

            [title_shown(t), t["kind"], t["rarity"].to_s, mine ? "held" : "", t["description"].to_s]
          end
          lines << f.table(rows, headers: ["Title", "Kind", "Rarity", "", ""])
        elsif held.empty?
          lines << "  You hold no titles."
        else
          rows = held.map do |t, e|
            note = [worn&.id == t.id ? "worn" : nil, e["until"] ? "until #{date(e['until'])}" : nil, Array(t["effects"]).empty? ? nil : "has effects",
                    title_eligible?(c, t) ? nil : "not wearable now"].compact.join(", ")
            [title_shown(t), t["position"], t["kind"], t["rarity"].to_s, note]
          end
          lines << f.table(rows, headers: ["Title", "Shown as", "Kind", "Rarity", ""])
        end
        lines << f.hint("#{command_name('title')} equip <name> | unequip | give <player> <name>;  #{command_name('titles')} all")
        f.lines(*lines)
      end

      def show_records(c, word = nil, cdoc: nil, own: true)
        f = fmt_for(c)
        cdoc ||= doc_for(c)
        word = word.to_s.strip
        cat = word.empty? ? nil : @defs.find(:record_category, word)
        raise ValidationError, "There is no record category called #{word}." if !word.empty? && !cat

        season = !@state["season"].nil?
        heads = ["Record", "Lifetime", "This week", "This month"] + (season ? ["This season"] : [])
        lines = [f.header(own ? "Records" : "Records of #{cdoc['name']}", cat&.name)]
        groups = cat ? [cat] : @defs.sorted(:record_category) + [nil]
        any = false
        groups.each do |g|
          rows = records_for(cdoc, own: own).select { |r, *_| g ? r["category"] == g.id : (r["category"].nil? || !@defs.get(:record_category, r["category"])) }
          rows = rows.reject { |_, l, *_| l.zero? } unless cat
          next if rows.empty?

          any = true
          lines << f.subheader(g ? g.name : "Other") unless cat
          lines << f.table(rows.map { |r, l, w, m, s| ["#{r.name}#{r['unit'] ? " (#{r['unit']})" : ''}", num(l), num(w), num(m)] + (season ? [num(s)] : []) },
                           headers: heads, align: [:l, :r, :r, :r, :r])
        end
        lines << "  Nothing is on record yet." unless any
        lines << f.hint("#{command_name('records')} <category>: #{@defs.sorted(:record_category).map { |k| k.name.downcase }.join(', ')}") unless cat
        f.lines(*lines)
      end

      def show_boards(c)
        f = fmt_for(c)
        lines = [f.header("Leaderboards", @state["season"] ? "Season: #{@state['season']['name']}" : nil)]
        boards = @defs.sorted(:leaderboard).select { |b| board_visible?(b, c) }
        boards.group_by { |b| b["category"].to_s }.sort_by { |_, list| list.map { |b| b["order"].to_i }.min }.each do |cat, list|
          lines << f.subheader(cat.empty? ? "General" : cat.tr("_", " ").capitalize)
          rows = list.map do |b|
            p = board_page(b, viewer: c, per: 1)
            lead = p["rows"].first
            [b.name, b["period"] == "lifetime" ? "" : b["period"], lead ? "#{lead['name']} (#{num(lead['value'])})" : (p["open"] ? "-" : "not enough yet"),
             p["me"] ? "you: #{ordinal(p['me']['rank'])}" : ""]
          end
          lines << f.table(rows, headers: ["Board", "Period", "Leader", ""])
        end
        lines << "  There are no leaderboards." if boards.empty?
        lines << "  Your standings are hidden from others ('#{command_name('leaderboards')} privacy off' shows them)." if subject(ckey(c))&.[]("priv")
        lines << f.hint("#{command_name('leaderboard')} <name> [page];  #{command_name('leaderboards')} privacy on|off")
        f.lines(*lines)
      end

      def show_board(c, bdef, page = 1)
        f = fmt_for(c)
        p = board_page(bdef, page: page, viewer: c)
        right = [p["period"] == "lifetime" ? nil : p["period"], p["pages"] > 1 ? "page #{p['page']} of #{p['pages']}" : nil].compact.join(", ")
        lines = [f.header(p["name"], right.empty? ? nil : right)]
        lines << "  #{p['description']}" if p["description"]
        if !p["open"]
          lines << "  Not enough have taken part yet (#{p['total']} of #{p['min_participants']})."
        elsif p["rows"].empty?
          lines << "  Nobody is ranked yet."
        else
          unit = p["unit"] ? " #{p['unit']}" : ""
          rows = p["rows"].map { |r| [ordinal(r["rank"]), r["me"] ? f.c(:good, r["name"]) : r["name"], "#{num(r['value'])}#{unit}"] }
          lines << f.table(rows, headers: ["", p["subject"] == "faction" ? "Faction" : (p["subject"] == "account" ? "Account" : "Name"), "Score"], align: [:r, :l, :r])
        end
        if p["hidden"] then lines << "  Your standings are hidden from others."
        elsif p["me"] && p["rows"].none? { |r| r["me"] } then lines << "  You are #{ordinal(p['me']['rank'])} with #{num(p['me']['value'])}."
        end
        if (prev = p["previous"]) && !prev["top"].to_a.empty?
          lines << "  Last time (#{prev['key']}): #{prev['top'].first(3).each_with_index.map { |(n, v), i| "#{ordinal(i + 1)} #{n} (#{num(v)})" }.join(', ')}"
        end
        f.lines(*lines)
      end

      HALL_WORDS = { "firsts" => "first", "first" => "first", "unique" => "unique", "records" => "record", "record" => "record",
                     "seasons" => "season", "season" => "season", "legacies" => "legacy", "legacy" => "legacy", "feats" => "feat",
                     "feat" => "feat" }.freeze
      HALL_NAMES = { "first" => "World-firsts", "unique" => "Unique feats", "record" => "Records held", "season" => "Seasons",
                     "legacy" => "Legacies", "feat" => "Feats" }.freeze

      def hall_line(h)
        who = h["title"] && h["kind"] == "legacy" ? "#{h['name']} (#{h['title']})" : h["name"]
        text = "#{who}: #{h['text']}#{h['value'] ? " (#{num(h['value'])})" : ''}"
        text += " until #{date(h['until'])}" if h["until"]
        text
      end

      def show_hall(c, word = nil, page = 1)
        f = fmt_for(c)
        word = word.to_s.downcase.strip
        kind = HALL_WORDS[word]
        raise ValidationError, "The hall has: #{HALL_WORDS.keys.select { |k| k.end_with?('s') || k == 'unique' }.uniq.join(', ')}." if !word.empty? && !kind

        lines = [f.header("Hall of Fame", kind && HALL_NAMES[kind])]
        if kind
          p = hall_page(kind: kind, page: page, public: !staff?(c))
          lines << "  Nothing yet." if p["entries"].empty?
          p["entries"].each do |h|
            lines << "  #{date(h['t'])}  #{hall_line(h)}"
            lines << "              #{h['records'].first(4).map { |n, v| "#{n} #{num(v)}" }.join(', ')}" if h["kind"] == "legacy" && !h["records"].to_a.empty?
            lines << "              #{h['note']}" if h["note"] && h["kind"] != "legacy"
          end
          lines << f.hint("page #{p['page']} of #{p['pages']}") if p["pages"] > 1
        else
          any = false
          HALL_KINDS.each do |k|
            list = hall(kind: k, public: !staff?(c))
            list = list.select { |h| h["until"].nil? } if k == "record"
            next if list.empty?

            any = true
            lines << f.subheader("#{HALL_NAMES[k]} (#{list.size})")
            list.first(3).each { |h| lines << "  #{date(h['t'])}  #{hall_line(h)}" }
          end
          lines << "  The hall stands empty." unless any
          lines << f.hint("#{command_name('halloffame')} firsts | unique | records | seasons | legacies | feats [page]")
        end
        f.lines(*lines)
      end

      # -- the Studio ------------------------------------------------------------------------------

      def stats_h
        { "enabled" => @enabled, "active" => active?, "subjects" => @subjects.size, "boards" => @boards.size,
          "achievements" => @defs.ids(:achievement).size, "titles" => @defs.ids(:title).size, "records" => @defs.ids(:record).size,
          "leaderboards" => @defs.ids(:leaderboard).size, "pending" => @state["pending"].size, "hall" => @state["hall"].size,
          "season" => @state.dig("season", "name"), "events" => @defs.events.keys.size, "last_tick_ms" => @last_tick_ms }.merge(@stats.transform_keys(&:to_s))
      end

      def subject_view(doc)
        c = world.find(doc["id"].split(":", 2).last)
        c = nil unless c.is_a?(Character)
        { "id" => doc["id"], "name" => doc["name"], "account" => doc["account"], "excluded" => doc["x"] == true, "private" => doc["priv"] == true,
          "gone" => doc["gone"], "online" => !c.nil?, "points" => doc["id"].start_with?("c:") ? points_of(doc) : nil,
          "title" => doc["title"],
          "achievements" => docs_of(doc).flat_map { |d| (d["ach"] || {}).map { |aid, e| { "id" => aid, "name" => @defs.achievement(aid)&.name || aid, "scope" => d["id"][0] == "a" ? "account" : "character" }.merge(e.slice("n", "t", "last", "by", "note", "paid", "sk")) } },
          "titles" => docs_of(doc).flat_map { |d| (d["titles"] || {}).map { |tid, e| { "id" => tid, "name" => @defs.title(tid)&.name || tid }.merge(e) } },
          "records" => records_for(doc).map { |r, l, w, m, s| { "id" => r.id, "name" => r.name, "lifetime" => l, "weekly" => w, "monthly" => m, "season" => s } },
          "unlocks" => Array(doc["unlocks"]), "cosmetics" => Array(doc["cosmetics"]),
          "owed" => open_owed(doc).sort_by { |r| [r["t"].to_i, r["i"].to_i] }.map { |r| r.slice("op", "ach", "n", "kind", "state", "tries", "error", "next", "got", "want") } }
      end
    end
  end
end
