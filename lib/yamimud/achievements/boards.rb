# frozen_string_literal: true

module YamiMUD
  module Achievements
    # Leaderboards and seasons (mixed into Achievements::System).
    #
    # A leaderboard is a table of subject -> [value, when it was reached],
    # kept as things happen: a record's board moves when the record does;
    # a board of statistics, wealth, equipment, companions or holdings is
    # sampled for a character when they log in, log out, when the thing
    # changes, and a few characters at a time on the tick. Nothing ever
    # scans every character to answer a request: a request reads a sorted
    # cache, rebuilt at most once per `refresh` seconds, a page at a time.
    #
    # Natural and effective statistics are different boards (source:
    # {stat:, kind: natural|effective}); neither is ever mixed with the
    # other.
    #
    # Who is shown (1.0.0 hardening): a character who keeps their
    # standings hidden is on no public list: not the board, not its last
    # period, not a season's standings, not the hall of fame. An account
    # is shown under the name of one of its characters who is eligible
    # and public ("Kael's household"), never its login, and not at all
    # when it has none. A board for staff only, or one with fewer than
    # min_participants, publishes nothing to the hall or to events.
    module Boards
      SUBJECT_PREFIX = { "character" => "c:", "account" => "a:", "faction" => "f:" }.freeze

      def board_key(bdef) = period_key(bdef["period"])
      def board_desc?(bdef) = bdef["sort"] != "asc"

      # The board's table for the period that is running (nil: a season's
      # board out of season).
      def board_state(bdef)
        key = board_key(bdef) or return nil
        b = (@boards[bdef.id] ||= { "id" => bdef.id, "key" => key, "e" => {} })
        board_rollover!(bdef, b, key) if b["key"] != key
        b
      end

      # A period has ended: its standings are kept (a season's best go to
      # the hall of fame), and the table starts again.
      def board_rollover!(bdef, b, key)
        list = public_standings(bdef, sorted_entries(bdef, b))
        b["prev"] = { "key" => b["key"], "n" => list.size, "top" => list.first(10).map { |k, v, _| [k, display_name(subject(k)), v] } }
        if bdef["period"] == "season" && (top = policy("season_top").to_i).positive? && publishable?(bdef, list)
          label = @state["seasons"].find { |s| s["key"] == b["key"] }&.[]("name") || b["key"]
          list.first(top).each_with_index do |(k, v, _), i|
            d = subject(k) or next
            hall!("season", d, "#{ordinal(i + 1)} in #{bdef.name}, #{label}", ref: "board:#{bdef.id}", value: v)
          end
        end
        b["e"] = {}
        b.delete("top")
        key ? b["key"] = key : @boards.delete(bdef.id)
        @rank.delete(bdef.id)
        board_dirty!(b)
      end

      # -- who is shown ----------------------------------------------------------------------------

      # The name a subject is shown under (nil: not shown at all).
      def display_name(doc)
        return nil unless doc
        return account_label(doc) if doc["id"].start_with?("a:")

        doc["name"]
      end

      # An account, by one of its characters who is eligible and public (the earliest known).
      def account_label(doc)
        d = members_of(doc["id"]).filter_map { |k| subject(k) }.select { |m| eligible_doc?(m) && !m["priv"] }.min_by { |m| [m["since"].to_i, m["name"].to_s] }
        d && format(policy("account_label").to_s.gsub("%{name}", "%<name>s"), name: d["name"])
      rescue ArgumentError, KeyError
        "#{d['name']}'s household"
      end

      # Whether a subject may be named on a public list now.
      def public_subject?(key)
        doc = subject(key) or return false
        case key.to_s[0]
        when "c" then !doc["priv"]
        when "a" then !account_label(doc).nil?
        else true
        end
      end

      def public_standings(_bdef, list) = list.select { |k, *| public_subject?(k) }

      # Whether a board's standings may go to the hall of fame, events and
      # announcements: a public board, with enough taking part.
      def publishable?(bdef, list) = bdef["visibility"] != "staff" && list.size >= [bdef["min_participants"].to_i, 1].max

      # A period's standings as shown now (hidden: too few took part, or
      # those who keep their standings hidden since).
      def previous_view(bdef, prev)
        return nil unless prev
        return prev.merge("top" => []) if prev["n"] && prev["n"].to_i < bdef["min_participants"].to_i

        top = Array(prev["top"]).filter_map do |row|
          next row if row.size == 2 # (kept before 1.0.0's hardening: names only)

          k, name, v = row
          d = subject(k)
          [name, v] if name && (d.nil? || d["gone"] || public_subject?(k))
        end
        prev.except("n").merge("top" => top)
      end

      def ordinal(n)
        suffix = (11..13).cover?(n % 100) ? "th" : { 1 => "st", 2 => "nd", 3 => "rd" }.fetch(n % 10, "th")
        "#{n}#{suffix}"
      end

      # Writes one subject's value (nil: they are not ranked).
      def board_set!(bdef, doc, value)
        return unless doc["id"].start_with?(SUBJECT_PREFIX.fetch(bdef["subject"]))

        b = board_state(bdef) or return
        key = doc["id"]
        min = bdef["minimum"]
        out = value.nil? || doc["gone"] || (doc["x"] && !bdef["include_staff"])
        out ||= min ? (board_desc?(bdef) ? value < min : value > min) : (board_desc?(bdef) && value <= 0)
        cur = b["e"][key]
        if out
          return unless cur

          b["e"].delete(key)
        else
          return if cur && cur[0] == value

          b["e"][key] = [value, now.round(2)]
        end
        board_dirty!(b)
        (r = @rank[bdef.id]) && r[:stale] = true
      end

      def board_record_update(bdef, doc, _rdef)
        board_set!(bdef, doc, value_of(doc, bdef.dig("source", "record"), bdef["period"], region: bdef["region"], ranked: true))
      end

      # What a sampled board ranks a character by (nil: nothing).
      def board_value(bdef, c, cdoc)
        src = bdef["source"]
        v = if src["stat"]
              @engine.rpg.value(c, src["stat"], (src["kind"] || "natural").to_sym)
            elsif src["achievements"]
              count = src["achievements"].to_s == "count"
              if bdef["subject"] == "account"
                account_achievements(c, cdoc, count)
              else
                list = ranked_earned(cdoc)
                count ? list.size : list.sum { |a, _| a["points"].to_i }
              end
            elsif src["wealth"]
              eco.carried(c, src["wealth"] == true ? eco.default_currency(nil) : src["wealth"].to_s) # (one currency for everyone ranked: the world's default)
            elsif src["equipment"]
              r = @engine.gear.ranks(c)[src["equipment"].to_s]
              r.is_a?(Hash) ? r["score"] : r
            elsif src["companions"]
              list = @engine.companions.companions_of(c)
              src["companions"].to_s == "count" ? list.size : list.map { |x| @engine.companions.level(x) }.max
            elsif src["territories"]
              @engine.territories.active? ? @engine.territories.held_by("c:#{c.id}").size : nil
            elsif src["structures"]
              @engine.construction.active? ? @engine.construction.owned_by("c:#{c.id}").size : nil
            elsif src["hook"]
              @defs.hooks[:boards][src["hook"].to_s]&.call(c, bdef, api)
            end
        v.is_a?(Numeric) ? (v == v.round ? v.round : v.round(2)) : nil
      end

      # An account's achievements: its own, and those of each of its
      # characters (kept in the account's document as each is looked at,
      # so no request adds them up from the characters).
      def account_achievements(c, cdoc, count)
        acct = account_doc(c)
        own = (cdoc["ach"] || {}).filter_map { |aid, e| e["n"].to_i.positive? ? @defs.achievement(aid) : nil }
        mine = [own.sum { |a| a["points"].to_i }, own.size]
        if (acct["chars"] ||= {})[cdoc["id"]] != mine
          acct["chars"][cdoc["id"]] = mine
          subject_dirty!(acct)
        end
        account_points(acct, count)
      end

      # Only eligible characters count (nil: the account has none, and is not ranked).
      def account_points(acct, count)
        mine = (acct["chars"] || {}).select { |k, _| eligible_doc?(subject(k)) }
        return nil if mine.empty?

        # (the account's own achievements count only when an eligible character earned them)
        shared = (acct["ach"] || {}).filter_map do |aid, e|
          next unless e["n"].to_i.positive? && ranked_entry?(e)

          @defs.achievement(aid)
        end
        mine.values.sum { |pts, n| count ? n : pts } + (count ? shared.size : shared.sum { |a| a["points"].to_i })
      end

      # A character's achievement boards, made again without them at hand.
      def character_achievement_boards!(cdoc)
        sampled_boards.each do |b|
          next unless b["subject"] == "character" && (src = b.dig("source", "achievements"))
          next unless @boards[b.id]&.dig("e", cdoc["id"]) || eligible_doc?(cdoc)

          list = ranked_earned(cdoc)
          guarded("leaderboard #{b.id}") { board_set!(b, cdoc, src.to_s == "count" ? list.size : list.sum { |a, _| a["points"].to_i }) }
        end
      end

      # An account's achievement boards, made again without a character at hand.
      def account_boards!(acct)
        sampled_boards.each do |b|
          next unless b["subject"] == "account" && (src = b.dig("source", "achievements"))

          guarded("leaderboard #{b.id}") { board_set!(b, acct, account_points(acct, src.to_s == "count")) }
        end
      end

      def faction_value(bdef, fid)
        src = bdef["source"]
        w = @engine.warfare
        v = case
            when src["faction"]
              case src["faction"].to_s
              # (staff and test characters are not counted)
              when "members" then (w.faction(fid)&.[]("members") || {}).keys.count { |id| (d = subject("c:#{id}")).nil? || eligible_doc?(d) }
              when "treasury" then w.treasury_balance(fid)
              when "territories" then w.territories_held(fid).size
              when "structures" then @engine.construction.active? ? @engine.construction.owned_by("faction:#{fid}").size : nil
              end
            when src["territories"] then w.territories_held(fid).size
            when src["structures"] then @engine.construction.active? ? @engine.construction.owned_by("faction:#{fid}").size : nil
            when src["hook"] then @defs.hooks[:boards][src["hook"].to_s]&.call(fid, bdef, api)
            end
        v.is_a?(Numeric) ? v : nil
      end

      def sampled_boards
        @sampled_version == @defs.version ? @sampled : begin
          @sampled_version = @defs.version
          @sampled = @defs.all(:leaderboard).values.reject { |b| b.dig("source", "record") }
        end
      end

      # Looks at a character again for the boards that are not a record's.
      def sample!(c, only: nil, stat: nil)
        return unless active? && c.is_a?(Character) && c.world

        cdoc = doc_for(c)
        sampled_boards.each do |b|
          src = b["source"]
          next if b["subject"] == "faction" || (only && !src[only]) || (stat && src["stat"].to_s != stat.to_s)

          doc = b["subject"] == "account" ? account_doc(c) : cdoc
          guarded("leaderboard #{b.id}") { board_set!(b, doc, board_value(b, c, cdoc)) }
        end
      end

      def sample_factions!
        w = @engine.warfare
        boards = sampled_boards.select { |b| b["subject"] == "faction" }
        return if boards.empty? || !w.active?

        w.factions.each do |f|
          doc = faction_doc(f["id"])
          boards.each { |b| guarded("leaderboard #{b.id}") { board_set!(b, doc, faction_value(b, f["id"])) } }
        end
      end

      # [[subject key, value, time], ...] best first; ties by who got there first.
      def sorted_entries(bdef, b)
        desc = board_desc?(bdef)
        b["e"].map { |k, (v, t)| [k, v, t] }.sort_by { |k, v, t| [desc ? -v : v, t, k] }
      end

      # The sorted, ranked cache of a board: {list: [[key, value, time, rank]], index: {key => position}}.
      def ranking(bdef)
        b = board_state(bdef) or return { list: [], index: {}, at: now }
        r = @rank[bdef.id]
        refresh = (bdef["refresh"] || policy("board_refresh")).to_f
        return r if r && (!r[:stale] || now - r[:at] < refresh)

        @stats[:board_rebuilds] += 1
        list = sorted_entries(bdef, b)
        cap = policy("max_board_entries").to_i
        if list.size > cap
          list[cap..].each { |k, _, _| b["e"].delete(k) }
          list = list.first(cap)
          board_dirty!(b)
        end
        shown = public_standings(bdef, list).first((bdef["size"] || policy("board_size")).to_i)
        rank = 0
        last = nil
        shown.each_with_index do |row, i|
          rank = i + 1 if bdef["ties"] == "earliest" || row[1] != last
          last = row[1]
          row << rank
        end
        r = @rank[bdef.id] = { list: shown, index: shown.each_with_index.to_h { |row, i| [row[0], i] }, at: now, stale: false }
        # (the hall follows public boards only, and only once enough take part)
        leader_check!(bdef, b, publishable?(bdef, shown) ? shown.first : nil) if bdef["hall"] && bdef["visibility"] != "staff"
        r
      end

      # A board the hall of fame follows: who leads it, and who did before.
      def leader_check!(bdef, b, top)
        key = top && top[0]
        return if b.dig("top", "s") == key

        was = b["top"]
        b["top"] = key ? { "s" => key, "since" => now.round } : nil
        b.delete("top") unless key
        board_dirty!(b)
        ref = "board:#{bdef.id}"
        @state["hall"].each { |h| h["until"] ||= now.round if h["ref"] == ref && h["kind"] == "record" }
        hall!("record", subject(key), "Leads #{bdef.name}", ref: ref, value: top[1]) if key && subject(key)
        state_dirty!
        publish(:leaderboard_leader_changed, leaderboard: bdef.id, subject: key, was: was && was["s"], value: top && top[1])
      end

      def board_visible?(bdef, viewer) = bdef["visibility"] != "staff" || viewer.nil? || viewer.is_a?(String) || staff?(viewer)

      # One page of a board, and where the viewer stands.
      def board_page(bdef, page: 1, viewer: nil, per: nil)
        r = ranking(bdef)
        per = (per || policy("page_size")).to_i.clamp(1, 200)
        total = r[:list].size
        pages = [(total.to_f / per).ceil, 1].max
        page = page.to_i.clamp(1, pages)
        open = total >= bdef["min_participants"].to_i
        mine = viewer.is_a?(Character) ? [ckey(viewer), akey(viewer)] + faction_ids(viewer).map { |f| fkey(f) } : []
        rows = open ? r[:list][(page - 1) * per, per].to_a.map do |k, v, t, rank|
          { "rank" => rank, "subject" => k, "name" => display_name(subject(k)) || "?", "value" => v, "t" => t, "me" => mine.include?(k) }
        end : []
        me = mine.filter_map { |k| (i = r[:index][k]) && { "rank" => r[:list][i][3], "value" => r[:list][i][1], "subject" => k } }.first
        { "id" => bdef.id, "name" => bdef.name, "description" => bdef["description"], "category" => bdef["category"], "period" => bdef["period"],
          "key" => board_state(bdef)&.[]("key"), "subject" => bdef["subject"], "unit" => board_unit(bdef), "total" => total, "page" => page,
          "pages" => pages, "open" => open, "min_participants" => bdef["min_participants"].to_i, "rows" => rows, "me" => open ? me : nil,
          "hidden" => viewer.is_a?(Character) && subject(ckey(viewer))&.[]("priv") == true, "previous" => previous_view(bdef, board_state(bdef)&.[]("prev")) }
      end

      def board_unit(bdef) = bdef["unit"] || ((rid = bdef.dig("source", "record")) && @defs.record(rid)&.[]("unit"))

      # Where a subject stands on a board (nil: not on it).
      def rank_of(bdef, key)
        r = ranking(bdef)
        (i = r[:index][key.to_s]) && r[:list][i][3]
      end

      # Whether a character's standings are shown to others.
      def set_privacy!(c, hidden)
        cdoc = doc_for(c)
        was = cdoc["priv"] == true
        hidden ? cdoc["priv"] = true : cdoc.delete("priv")
        subject_dirty!(cdoc)
        @rank = {}
        audit!(:privacy_changed, by: c, subject: cdoc["id"], hidden: hidden) if was != hidden
        hidden
      end

      # Staff: every record's board from the documents (after definitions
      # change, or to put right what was edited by hand). The one place
      # that reads every subject, and only when asked.
      def rebuild_boards!(by)
        staff!(by)
        n = 0
        index_members!
        @subjects.each_value { |d| rebuild_ranked!(d) if aggregate?(d) }
        @defs.all(:leaderboard).each_value do |b|
          next unless b.dig("source", "record")

          st = board_state(b) or next
          st["e"] = {}
          subjects.each do |doc|
            board_record_update(b, doc, nil)
            n += 1
          end
          board_dirty!(st)
        end
        world.players.each { |c| sample!(c) }
        sample_factions!
        @rank = {}
        audit!(:boards_rebuilt, by: by, entries: n)
        n
      end

      def boards_tick!
        online = world.players.select { |c| c.online? }
        unless online.empty?
          per = policy("sample_per_tick").to_i
          @sample_at = (@sample_at.to_i % online.size)
          online.rotate(@sample_at).first(per).each do |c|
            guarded("sample #{c.name}") do
              sample!(c)
              check!(c)
            end
          end
          @sample_at += per
        end
        guarded("faction boards") { sample_factions! }
        @defs.all(:leaderboard).each_value do |b|
          guarded("leaderboard #{b.id}") do
            st = @boards[b.id]
            board_rollover!(b, st, board_key(b)) if st && st["key"] != board_key(b)
            ranking(b) if b["hall"]
          end
        end
      end

      # -- seasons ---------------------------------------------------------------------------------

      def season = @state["season"]

      # Starts a season: a defined one by id, or one of staff's own naming.
      def start_season!(by, id = nil, name: nil, ends: nil)
        staff!(by) if by
        raise ValidationError, "#{@state['season']['name']} is running: end it first." if @state["season"]

        sdef = id && @defs.season(id)
        raise ValidationError, "There is no season #{id}." if id && !sdef && name.nil?

        sid = sdef ? sdef.id : Achievements.id!((id || name).to_s.downcase.gsub(/[^a-z0-9]+/, "_").sub(/\A_+/, "").sub(/_+\z/, ""), "season id")
        n = @state["season_runs"][sid].to_i + 1
        @state["season_runs"][sid] = n
        ends ||= sdef && sdef["ends"] && Achievements.date!(sdef["ends"], "ends")
        s = { "id" => sid, "n" => n, "key" => "#{sid}##{n}", "name" => name || sdef&.name || sid.tr("_", " ").capitalize, "started" => now.round }
        s["ends"] = ends.to_f.round if ends
        @state["season"] = s
        @state["seasons"] << s.dup
        @state["seasons"].shift while @state["seasons"].size > 100
        state_dirty!
        @rank = {}
        audit!(:season_started, by: by, season: s["key"])
        publish(:ranking_season_started, season: s["id"], key: s["key"], name: s["name"], ends: s["ends"])
        world.players.select(&:online?).each do |c|
          tell(c, "{byellow}A new season begins: #{s['name']}.{x}")
          gmcp(c, "Achievements.Season", season_view)
        end
        s
      end

      # Ends the season: its boards' best go to the hall of fame, seasonal
      # records and achievements start again with the next one.
      def end_season!(by)
        staff!(by) if by
        s = @state["season"] or raise ValidationError, "No season is running."
        standings = {}
        @defs.all(:leaderboard).each_value do |b|
          next unless b["period"] == "season" && (st = @boards[b.id]) && st["key"] == s["key"]

          list = public_standings(b, sorted_entries(b, st))
          standings[b.id] = list.first(3).map { |k, v, _| [display_name(subject(k)), v] } if publishable?(b, list)
        end
        (past = @state["seasons"].find { |x| x["key"] == s["key"] }) && past.merge!("ended" => now.round, "standings" => standings)
        @state["season"] = nil
        @defs.all(:leaderboard).each_value do |b|
          next unless b["period"] == "season" && (st = @boards[b.id])

          board_rollover!(b, st, nil)
          world&.queue_write("#{Store::BOARD_DIR}/#{safe_file(b.id)}.json", -> { @boards[b.id] ? Gear.deep_copy(@boards[b.id]) : :delete })
        end
        state_dirty!
        @rank = {}
        audit!(:season_ended, by: by, season: s["key"])
        publish(:ranking_season_ended, season: s["id"], key: s["key"], name: s["name"], standings: standings)
        world.players.select(&:online?).each do |c|
          tell(c, "{byellow}The season has ended: #{s['name']}.{x}")
          gmcp(c, "Achievements.Season", season_view)
        end
        s
      end

      # Seasons with dates start and end by themselves.
      def seasons_tick!
        t = now
        if (s = @state["season"])
          end_season!(nil) if s["ends"] && t >= s["ends"].to_f
          return
        end
        @defs.sorted(:season).each do |d|
          st = d["starts"] && Achievements.date!(d["starts"], "starts")
          en = d["ends"] && Achievements.date!(d["ends"], "ends")
          next unless st && t >= st && (en.nil? || t < en)
          next if @state["seasons"].any? { |x| x["id"] == d.id && x["started"].to_f >= st }

          start_season!(nil, d.id)
          break
        end
      end
    end
  end
end
