# frozen_string_literal: true

module YamiMUD
  module Achievements
    # Records: numbers kept from the engine's own events (mixed into
    # Achievements::System).
    #
    # A record_stat names a `source` (one of SOURCES, or a pack's
    # record_source hook) or lists what to `track` ({event:, who:, amount:,
    # where:, unique:}). A value is kept for the character, for their
    # account, and (faction: true) for the factions they belong to; for
    # all time, this week, this month and this season; and (regional:
    # true) by the area it happened in.
    #
    # Nothing here trusts a player: only events the engine publishes move a
    # record, each source leaves out what would be farming (one's own
    # companions and other characters of one's own account, the same
    # victim again within policy.repeat_window, talking to an empty room),
    # and a record's own cooldown and max_per_hour bound the rest.
    module Tracking
      # Built-in sources: the events they hear (the work is in #source_rows).
      SOURCES = {
        "kills" => { events: %w[combat_character_defeated], text: "opponents (not players) defeated" },
        "boss_kills" => { events: %w[combat_character_defeated], text: "opponents flagged boss defeated" },
        "player_defeats" => { events: %w[combat_character_defeated], text: "other players defeated (each victim once per repeat_window)" },
        "victories" => { events: %w[combat_character_defeated], text: "any opponent defeated" },
        "defeats" => { events: %w[combat_character_defeated], text: "times defeated" },
        "deaths" => { events: %w[combat_character_died], text: "times killed" },
        "damage_dealt" => { events: %w[combat_damage_applied], text: "damage dealt to others" },
        "damage_taken" => { events: %w[combat_damage_applied], text: "damage taken" },
        "healing_done" => { events: %w[resource_changed], text: "resources restored to others" },
        "distance" => { events: %w[after_move], text: "rooms travelled" },
        "rooms_discovered" => { events: %w[after_move], text: "different rooms entered" },
        "quests_completed" => { events: %w[quest_completed], text: "different quests completed" },
        "items_crafted" => { events: %w[item_crafted], text: "items made" },
        "items_enhanced" => { events: %w[item_enhanced], text: "successful enhancements" },
        "equipment_advanced" => { events: %w[equipment_advanced], text: "equipment levels gained" },
        "resources_gathered" => { events: %w[resource_extracted harvested], text: "resources extracted and harvested" },
        "wealth_earned" => { events: %w[economy_money_moved], text: "money earned (never from other players; policy.income_types)" },
        "wealth_spent" => { events: %w[economy_money_moved], text: "money spent (never to other players; policy.spend_types)" },
        "purchases" => { events: %w[bought], text: "purchases from shops" },
        "businesses_founded" => { events: %w[economy_business_created], text: "businesses founded" },
        "properties_bought" => { events: %w[property_purchased], text: "properties bought" },
        "territories_founded" => { events: %w[territory_founded], text: "territories founded" },
        "territories_captured" => { events: %w[war_territory_captured], text: "territories taken in war (factions)" },
        "objectives_captured" => { events: %w[war_objective_captured], text: "objectives taken in war (factions)" },
        "war_contribution" => { events: %w[war_contribution], text: "war contribution points" },
        "structures_built" => { events: %w[construction_completed], text: "structures built" },
        "companions_acquired" => { events: %w[companion_acquired], text: "companions acquired" },
        "companions_tamed" => { events: %w[companion_tamed], text: "companions tamed" },
        "companion_level" => { events: %w[companion_leveled], text: "a companion's level (use aggregate: max)" },
        "companions_evolved" => { events: %w[companion_evolved], text: "companion evolutions" },
        "social" => { events: %w[said emoted], text: "speech and emotes others were there for (once per social_cooldown)" },
        "world_events" => { events: %w[world_event], text: "world events present for" }
      }.freeze

      # Who an event is about, when a tracker doesn't say.
      WHO_KEYS = %w[actor character owner by entity buyer].freeze

      # (1.0.26) a practice target, whose blows and hurts are no record
      def training?(e) = !!(e && @engine.combat.respond_to?(:practice_withholds?) && @engine.combat.practice_withholds?(e, "records"))

      # -- time ------------------------------------------------------------------------------------

      def week_key(t = now) = Time.at(t).utc.strftime("%G-W%V")
      def month_key(t = now) = Time.at(t).utc.strftime("%Y-%m")
      def season_key = @state.dig("season", "key")

      def period_key(period)
        case period.to_s
        when "weekly" then week_key
        when "monthly" then month_key
        when "season" then season_key
        else "l"
        end
      end

      # -- values ----------------------------------------------------------------------------------

      CELL = { "weekly" => "w", "monthly" => "m", "season" => "s" }.freeze

      def cell_value(cell, period)
        return 0 unless cell
        return cell["l"] || 0 if period.nil? || period.to_s == "lifetime"

        k = CELL[period.to_s] or return 0
        pair = cell[k]
        key = period_key(period)
        pair && key && pair[0] == key ? pair[1] : 0
      end

      # A record's value for a subject document. ranked: an account's or a
      # faction's total from its eligible characters only (what the
      # leaderboards rank); otherwise everything on record.
      def value_of(doc, rid, period = nil, region: nil, ranked: false)
        return 0 unless doc

        src = ranked && aggregate?(doc) ? (doc["rk"] || {}) : doc
        cell = region ? src.dig("reg", rid.to_s, region.to_s) : src.dig("rec", rid.to_s)
        cell_value(cell, period)
      end

      def aggregate?(doc) = doc["id"].start_with?("a:", "f:")

      # Whether what a character does counts toward rankings: not staff or
      # a test character (policy.exclude_roles, exclude_flags), not gone.
      # Their own records are kept all the same.
      def eligible_doc?(doc) = !doc.nil? && !doc["x"] && !doc["gone"]

      # A character's (or a subject key's) record.
      def record_value(who, rid, period = nil, region: nil)
        value_of(subject(who.is_a?(String) ? who : ckey(who)), rid, period, region: region)
      end

      def bump_cell!(cell, agg, amount)
        up = lambda do |old|
          case agg
          when "max" then old.nil? || amount > old ? amount : old
          when "last" then amount
          else (old || 0) + amount
          end
        end
        t = now.round(3)
        # (each value carries when it last changed: "last" is combined by time, not by who comes first)
        cell["l"] = up.call(cell["l"])
        cell["lt"] = t
        { "w" => week_key, "m" => month_key, "s" => season_key }.each do |k, key|
          next unless key

          pair = cell[k]
          cell[k] = [key, up.call(pair && pair[0] == key ? pair[1] : nil), t]
        end
      end

      def bump_doc!(doc, rdef, amount, region)
        cell = (doc["rec"][rdef.id] ||= {})
        before = cell["l"]
        bump_layer!(doc, rdef, amount, region)
        cell["t"] = now.round
        subject_dirty!(doc)
        cell["l"] != before || rdef["aggregate"] == "sum"
      end

      # One layer of cells ({"rec" => {record => cell}, "reg" => {record => {region => cell}}}).
      def bump_layer!(layer, rdef, amount, region)
        bump_cell!(((layer["rec"] ||= {})[rdef.id] ||= {}), rdef["aggregate"], amount)
        bump_cell!((((layer["reg"] ||= {})[rdef.id] ||= {})[region.to_s] ||= {}), rdef["aggregate"], amount) if region && rdef["regional"]
      end

      # -- what rankings count ---------------------------------------------------------------------
      #
      # An account's or a faction's document keeps everything on record
      # ("rec": its own achievements read it) and, apart, the total of
      # what its eligible characters did ("rk": its leaderboards read
      # it). A faction also keeps who contributed what ("by"; "*" is the
      # faction's own), so the total can be made again when someone's
      # eligibility changes; an account's is made from its characters'
      # own records.

      # values: [[value, time], ...]. "last" is the most recent (a value
      # kept before times were, counts as the oldest; ties keep the order given).
      def combine(values, agg)
        case agg
        when "max" then values.map(&:first).max
        when "last" then values.each_with_index.max_by { |(_, t), i| [t.to_f, i] }[0][0]
        else values.sum(&:first)
        end
      end

      def combine_cells(cells, agg)
        out = {}
        ls = cells.filter_map { |c| c["l"].nil? ? nil : [c["l"], c["lt"] || c["t"]] }
        unless ls.empty?
          out["l"] = combine(ls, agg)
          out["lt"] = ls.map { |_, t| t.to_f }.max
        end
        { "w" => week_key, "m" => month_key, "s" => season_key }.each do |k, key|
          next unless key

          vs = cells.filter_map { |c| c[k].is_a?(Array) && c[k][0] == key ? [c[k][1], c[k][2]] : nil }
          out[k] = [key, combine(vs, agg), vs.map { |_, t| t.to_f }.max] unless vs.empty?
        end
        out
      end

      def merge_layers(layers)
        out = { "rec" => {}, "reg" => {} }
        rids = layers.flat_map { |l| (l["rec"] || {}).keys + (l["reg"] || {}).keys }.uniq
        rids.each do |rid|
          agg = @defs.record(rid)&.[]("aggregate") || "sum"
          cells = layers.filter_map { |l| l.dig("rec", rid) }
          out["rec"][rid] = combine_cells(cells, agg) unless cells.empty?
          regions = layers.flat_map { |l| (l.dig("reg", rid) || {}).keys }.uniq
          regions.each { |reg| (out["reg"][rid] ||= {})[reg] = combine_cells(layers.filter_map { |l| l.dig("reg", rid, reg) }, agg) }
        end
        out
      end

      def members_of(akey) = (@members ||= {})[akey.to_s]&.keys || []

      def index_members!
        @members = {}
        @subjects.each_value { |d| (@members["a:#{d['account']}"] ||= {})[d["id"]] = true if d["id"].start_with?("c:") && d["account"] }
      end

      # The ranked total of an account or a faction, made again from who is eligible now.
      def rebuild_ranked!(doc)
        layers = if doc["id"].start_with?("a:")
                   members_of(doc["id"]).filter_map { |k| (d = subject(k)) && eligible_doc?(d) ? d : nil }
                 else
                   (doc["by"] || {}).filter_map { |k, l| k == "*" || eligible_doc?(subject(k)) ? l : nil }
                 end
        doc["rk"] = merge_layers(layers)
        subject_dirty!(doc)
        (@defs.all(:leaderboard).values.select { |b| b.dig("source", "record") && doc["id"].start_with?(Boards::SUBJECT_PREFIX[b["subject"]]) })
          .each { |b| board_record_update(b, doc, nil) }
      end

      # Saves from before rankings were kept apart: an account's total is
      # made from its characters; a faction's earlier total becomes its own.
      def migrate_ranked!
        @subjects.each_value do |d|
          if d["id"].start_with?("f:") && !d.key?("by")
            d["by"] = { "*" => { "rec" => Gear.deep_copy(d["rec"] || {}), "reg" => Gear.deep_copy(d["reg"] || {}) } }
            rebuild_ranked!(d)
          elsif d["id"].start_with?("a:") && !d.key?("rk")
            rebuild_ranked!(d)
          end
        end
      end

      # A character's eligibility changed (a role, a flag, a legacy): their
      # place on the character boards, and their part of their account's
      # and factions' totals, follow at once.
      def eligibility_changed!(cdoc)
        key = cdoc["id"]
        @defs.all(:leaderboard).each_value do |b|
          next unless b["subject"] == "character" && (st = @boards[b.id])

          if b.dig("source", "record")
            board_record_update(b, cdoc, nil)
          elsif (cdoc["gone"] || (cdoc["x"] && !b["include_staff"])) && st["e"].delete(key)
            board_dirty!(st)
          end
        end
        if (acct = cdoc["account"] && subject("a:#{cdoc['account']}"))
          rebuild_ranked!(acct)
          account_boards!(acct)
          # (the account's achievements this character earned may no longer count for the others)
          members_of(acct["id"]).each { |k| (d = subject(k)) && character_achievement_boards!(d) }
        end
        @subjects.each_value { |d| rebuild_ranked!(d) if d["id"].start_with?("f:") && d.dig("by", key) }
        @rank = {}
      end

      # -- the one way a record moves ------------------------------------------------------------

      # Adds to (or, by its aggregate, raises or sets) a record for a
      # character: theirs, their account's and their factions'. `who` is a
      # Character, or a character's id when they are away (then only what
      # is already known of them is used). unique: counted once ever for
      # this key. Returns the amount counted (0: nothing).
      def record!(who, rid, amount = 1, region: nil, unique: nil, again: nil, trusted: false)
        return 0 unless active?

        rdef = @defs.record(rid) or return 0
        # (what a reward moves never counts: no achievement pays for its own next time)
        return 0 if @paying.to_i.positive? && !trusted

        amount = amount.to_f
        return 0 unless amount.finite? && (amount.positive? || rdef["aggregate"] != "sum")

        amount = amount.round if amount == amount.round

        c = who.is_a?(Character) ? who : nil
        doc = c ? doc_for(c) : subject(ckey(who))
        return 0 unless doc && !doc["gone"]

        t = now
        unless trusted
          amount = limited(doc, rdef, amount, t, unique: unique, again: again)
          return 0 if amount.nil?
        end
        region ||= c&.room&.id.to_s.split(":").first if rdef["regional"]
        touched = [doc]
        ranked = eligible_doc?(doc)
        bump_doc!(doc, rdef, amount, region)
        acct = doc["account"] && subject!("a:#{doc['account']}", name: doc["account"])
        if acct
          bump_doc!(acct, rdef, amount, region)
          bump_layer!((acct["rk"] ||= {}), rdef, amount, region) if ranked
          touched << acct
        end
        if rdef["faction"]
          faction_ids(c || doc).each do |fid|
            fd = faction_doc(fid)
            bump_doc!(fd, rdef, amount, region)
            bump_layer!(((fd["by"] ||= {})[doc["id"]] ||= {}), rdef, amount, region)
            bump_layer!((fd["rk"] ||= {}), rdef, amount, region) if ranked
            touched << fd
          end
        end
        record_moved(rdef, touched, c)
        amount
      end

      # The same for a faction as a whole (an objective taken, a war won).
      def record_faction!(fid, rid, amount = 1, region: nil)
        return 0 unless active?

        rdef = @defs.record(rid) or return 0
        fd = faction_doc(fid) or return 0
        bump_doc!(fd, rdef, amount, region)
        bump_layer!(((fd["by"] ||= {})["*"] ||= {}), rdef, amount, region)
        bump_layer!((fd["rk"] ||= {}), rdef, amount, region)
        record_moved(rdef, [fd], nil)
        amount
      end

      def faction_ids(who)
        w = @engine.warfare
        return [] unless w.active?

        YamiMUD.best_effort("achievements: factions") { w.factions_of(who.is_a?(Hash) ? who["id"].split(":", 2).last : who) } || []
      end

      def faction_doc(fid)
        name = YamiMUD.best_effort("achievements: faction name") { @engine.warfare.faction(fid)&.[]("name") } || fid.to_s
        d = subject!(fkey(fid), name: name)
        d["name"] = name
        d
      end

      # What a record's own limits leave of an amount (nil: nothing).
      def limited(doc, rdef, amount, t, unique: nil, again: nil)
        lim = (doc["lim"] ||= {})
        if unique
          set = ((doc["uq"] ||= {})[rdef.id] ||= {})
          return nil if set.key?(unique.to_s) || set.size >= policy("max_unique").to_i

          set[unique.to_s] = 1
        end
        if again # (the same thing again: once per repeat_window)
          rw = (lim["rw"] ||= {})
          rw.delete_if { |_, at| t - at > policy("repeat_window").to_f } if rw.size > 200
          key = "#{rdef.id}|#{again}"
          return nil if rw[key] && t - rw[key] < policy("repeat_window").to_f

          rw[key] = t.round
        end
        if (cd = rdef["cooldown"].to_f).positive?
          last = (lim["cd"] ||= {})[rdef.id]
          return nil if last && t - last < cd

          lim["cd"][rdef.id] = t.round(1)
        end
        if (cap = rdef["max_per_hour"].to_f).positive?
          hour = (t / 3600).floor
          h = (lim["hr"] ||= {})[rdef.id]
          h = lim["hr"][rdef.id] = [hour, 0] unless h && h[0] == hour
          room = cap - h[1]
          return nil unless room.positive?

          amount = [amount, room].min
          h[1] += amount
        end
        amount
      end

      def record_moved(rdef, docs, c)
        @stats[:record_changes] += 1
        docs.each do |doc|
          @defs.boards_by_record[rdef.id]&.each { |bid| board_record_update(@defs.leaderboard(bid), doc, rdef) }
        end
        ids = @defs.by_record[rdef.id]
        ids&.each { |aid| consider!(c, @defs.achievement(aid), docs.first) } if docs.first["id"].start_with?("c:")
      end

      # -- events ----------------------------------------------------------------------------------

      def on_tracked(name, e)
        list = @defs.events[name.to_s] or return
        done = {}
        list.each do |rid, how, spec|
          rows = if how == :track
                   track_rows(spec, e)
                 elsif SOURCES.key?(spec)
                   (done[spec] ||= source_rows(spec, name.to_s, e))
                 else
                   hook = @defs.hooks[:sources][spec]
                   hook ? (guarded("record_source #{spec}") { hook.call(name.to_s, e.respond_to?(:data) ? e.data : e, api) } || []) : []
                 end
          Array(rows).each do |who, amount, opts|
            opts ||= {}
            if who.is_a?(String) && who.start_with?("faction:")
              record_faction!(who.split(":", 2).last, rid, amount || 1, region: opts[:region])
            elsif who
              record!(who, rid, amount || 1, **opts.slice(:region, :unique, :again))
            end
          end
        end
      end

      def pay(e, key) = e[key.to_sym]

      # A pack's own tracker: {event:, who:, amount:, where:, unique:, region:}.
      def track_rows(t, e)
        (t["where"] || {}).each do |k, want|
          got = token(pay(e, k))
          return [] unless Array(want).map(&:to_s).include?(got)
        end
        who = t["who"] ? pay(e, t["who"]) : WHO_KEYS.lazy.map { |k| pay(e, k) }.find { |v| v.is_a?(Character) }
        who = controller(who)
        return [] unless who.is_a?(Character)

        amt = t["amount"]
        amount = case amt
                 when Numeric then amt
                 when nil then 1
                 else
                   v = pay(e, amt)
                   v.respond_to?(:size) && !v.is_a?(Numeric) ? v.size : v.to_f
                 end
        opts = {}
        opts[:unique] = token(pay(e, t["unique"])) if t["unique"]
        opts[:region] = token(pay(e, t["region"])).split(":").first if t["region"]
        [[who, amount, opts]]
      end

      # What a payload value is called in a where: or unique: (an entity's
      # prototype or id, a definition's id, or the value itself).
      def token(v)
        if v.respond_to?(:proto_id) && v.proto_id then v.proto_id.to_s
        elsif v.respond_to?(:key) && !v.is_a?(Hash) then v.key.to_s
        elsif v.respond_to?(:id) then v.id.to_s
        else v.to_s
        end
      end

      # The character answerable for an entity: itself, or whoever owns a companion.
      def controller(e)
        return e if e.is_a?(Character) || e.nil?

        cs = @engine.companions
        YamiMUD.best_effort("achievements: owner") { cs.respond_to?(:companion?) && cs.companion?(e) ? cs.owner_of(e) : nil }
      end

      def same_player?(a, b)
        a.is_a?(Character) && b.is_a?(Character) && (a.equal?(b) || a.account_name.to_s.casecmp?(b.account_name.to_s))
      end

      def own?(c, victim) = same_player?(c, victim) || same_player?(c, controller(victim))

      def boss?(e)
        return false unless e

        (e.respond_to?(:flag?) && e.flag?("boss")) ||
          YamiMUD.best_effort("achievements: boss") { e.respond_to?(:proto_id) && world.prototype(e.proto_id)&.dig("props", "boss") } == true
      end

      def area_of(room) = room && (room.respond_to?(:id) ? room.id : room).to_s.split(":").first

      # [[who, amount, {unique:, again:, region:}], ...] for a built-in source.
      def source_rows(src, name, e)
        case src
        when "kills", "boss_kills", "player_defeats", "victories", "defeats"
          victim = e[:entity]
          by = controller(e[:controller]) || controller(e[:by])
          return [[victim, 1, {}]] if src == "defeats" && victim.is_a?(Character)
          return [] if src == "defeats" || !by.is_a?(Character) || own?(by, victim)

          pvp = victim.is_a?(Character)
          region = { region: area_of(victim.respond_to?(:room) ? victim.room : nil) }
          case src
          when "kills" then pvp ? [] : [[by, 1, region]]
          when "boss_kills" then !pvp && boss?(victim) ? [[by, 1, region]] : []
          when "player_defeats" then pvp ? [[by, 1, region.merge(again: victim.id)]] : []
          else [[by, 1, pvp ? region.merge(again: victim.id) : region]]
          end
        when "deaths"
          e[:entity].is_a?(Character) ? [[e[:entity], 1, {}]] : []
        when "damage_dealt"
          o = e[:outcome]
          by = controller(o.respond_to?(:controller) && o.controller) || controller(o.respond_to?(:attacker) ? o.attacker : nil)
          by.is_a?(Character) && !own?(by, e[:target]) && !training?(e[:target]) ? [[by, e[:amount].to_f, {}]] : []
        when "damage_taken"
          o = e[:outcome]
          e[:target].is_a?(Character) && !training?(o.respond_to?(:attacker) ? o.attacker : nil) ? [[e[:target], e[:amount].to_f, {}]] : []
        when "healing_done"
          by = controller(e[:by])
          gain = e[:value].to_f - e[:was].to_f
          ok = by.is_a?(Character) && gain.positive? && e[:entity] && !own?(by, e[:entity]) && e[:reason].to_s.match?(/heal|restor|treat|mend|cure/)
          ok ? [[by, gain, {}]] : []
        when "distance"
          e[:actor].is_a?(Character) && e[:to] && !e[:to].equal?(e[:from]) ? [[e[:actor], 1, { region: area_of(e[:to]) }]] : []
        when "rooms_discovered"
          e[:actor].is_a?(Character) && e[:to] ? [[e[:actor], 1, { unique: e[:to].id, region: area_of(e[:to]) }]] : []
        when "quests_completed"
          e[:actor].is_a?(Character) ? [[e[:actor], 1, { unique: e[:quest] }]] : []
        when "items_crafted"
          e[:actor].is_a?(Character) ? [[e[:actor], [Array(e[:items]).size, 1].max, {}]] : []
        when "items_enhanced"
          e[:actor].is_a?(Character) && e[:success] != false ? [[e[:actor], 1, {}]] : []
        when "equipment_advanced"
          e[:actor].is_a?(Character) ? [[e[:actor], 1, {}]] : []
        when "resources_gathered"
          who = e[:character] || e[:actor]
          n = name == "harvested" ? Array(e[:items]).size : e[:amount].to_f
          who.is_a?(Character) && n.positive? ? [[who, n, {}]] : []
        when "wealth_earned", "wealth_spent"
          money_rows(e, src == "wealth_earned")
        when "purchases"
          e[:actor].is_a?(Character) ? [[e[:actor], 1, {}]] : []
        when "businesses_founded", "territories_founded"
          who = e[:by] || e[:character]
          who.is_a?(Character) ? [[who, 1, {}]] : []
        when "properties_bought"
          ref = e[:buyer].to_s
          ref.start_with?("c:") ? [[world.find(ref[2..]) || ref[2..], 1, { unique: e[:property] }]] : []
        when "territories_captured", "objectives_captured"
          e[:faction] ? [["faction:#{e[:faction]}", 1, {}]] : []
        when "war_contribution"
          e[:character].is_a?(Character) && e[:points].to_f.positive? ? [[e[:character], e[:points].to_f, {}]] : []
        when "structures_built"
          e[:by] && e[:kind].to_s == "build" ? [[world.find(e[:by].to_s) || e[:by].to_s, 1, { unique: e[:structure] }]] : []
        when "companions_acquired", "companions_tamed"
          e[:owner].is_a?(Character) ? [[e[:owner], 1, { unique: e[:companion].respond_to?(:id) ? e[:companion].id : nil }]] : []
        when "companion_level"
          e[:owner].is_a?(Character) ? [[e[:owner], e[:level].to_i, {}]] : []
        when "companions_evolved"
          e[:owner].is_a?(Character) && !e[:reverted] ? [[e[:owner], 1, {}]] : []
        when "social"
          c = e[:actor]
          room = e[:room] || (c.respond_to?(:room) ? c.room : nil)
          return [] unless c.is_a?(Character) && room && e[:message].to_s.strip.length >= 2

          heard = room.respond_to?(:characters) ? room.characters : Array(room.respond_to?(:entities) ? room.entities : nil).grep(Character)
          return [] unless heard.any? { |o| o.is_a?(Character) && !same_player?(c, o) && o.online? }

          lim = (doc_for(c)["lim"] ||= {})
          return [] if lim["social"] && now - lim["social"] < policy("social_cooldown").to_f

          lim["social"] = now.round
          [[c, 1, {}]]
        when "world_events"
          scope = e[:scope].to_s
          kind, key = scope.split(":", 2)
          world.players.select(&:online?).select do |c|
            next true if scope.empty?

            area = c.room&.area
            kind == "area" ? area&.key.to_s == key : (area && YamiMUD.best_effort("achievements: zone") { world.zone_chain(area).any? { |z| (z.respond_to?(:key) ? z.key : z).to_s == key } } == true)
          end.map { |c| [c, 1, { again: "event:#{e[:id]}" }] }
        else []
        end
      end

      # Money a character was paid (or paid out), unless a character is on
      # the other side: what players pass between themselves is neither
      # earned nor spent, however often it goes round. Only the kinds of
      # payment the policy names count (not deposits, escrow or refunds).
      def money_rows(e, earned)
        who, other = earned ? [e[:to], e[:from]] : [e[:from], e[:to]]
        return [] unless who.is_a?(Character) && !other.is_a?(Character)
        return [] if e[:source].to_s == "achievement" # (an achievement's reward is not money earned)
        return [] unless Array(policy(earned ? "income_types" : "spend_types")).include?(e[:type].to_s)

        [[who, e[:amount].to_i, {}]]
      end
    end
  end
end
