# frozen_string_literal: true

module YamiMUD
  module Territory
    # What players and the Studio see of territories (mixed into
    # Territory::System). Text for the `territory` command; Hashes for
    # the Studio and the scripting API; validation for builders.
    module Views
      def label(h) = "#{h.name} {dim}(#{h.type.name.downcase}#{h.founded? ? ', founded' : ''}){x}"

      def summary_line(h)
        holder = h.controller ? controller_name(h.controller) : "nobody"
        extra = h.suspended? ? " {red}(suspended){x}" : ""
        "#{label(h)} — #{h.state}, #{holder}#{extra}"
      end

      def here_text(c)
        list = at(c.room)
        return "No territory claims this place." if list.empty?

        lines = ["{bwhite}Territories here{x} (outermost first):"]
        list.each { |h| lines << "  #{summary_line(h)}" }
        inner = list.last
        open = TOPICS.reject { |t| permit(c, t, c.room, quiet: true)[0] }
        lines << (open.empty? ? "You may do anything the world allows here." : "Not allowed to you here: #{open.join(', ')}.")
        if OPEN.include?(inner.state) && !inner.protected? && inner.type["claimable"]
          lines << "{green}#{inner.name} can be claimed ('territory claim').{x}"
        end
        found = foundable_types.reject { |t| list.any? { |h| h.level == t["level"].to_i } }
        lines << "Here you could found: #{found.map { |t| t.name.downcase }.join(', ')} ('territory found <type> <name>')." unless found.empty?
        lines.join("\n")
      end

      def list_text(c, filter = nil)
        list = case filter.to_s
               when "", "all" then holdings
               when "mine" then holdings.select { |h| (h.controller && member?(c, h.controller)) || authority?(c, h) }
               when "claimable", "open" then holdings.select { |h| OPEN.include?(h.state) && !h.protected? && h.type["claimable"] }
               else
                 t = @defs.find(:type, filter) or raise ValidationError, "No such kind of territory (mine, claimable, or a type)."
                 holdings.select { |h| h.type.equal?(t) }
               end
        return "No territories." if list.empty?

        list = list.sort_by { |h| [h.level, h.name] }
        rows = list.first(200).map { |h| "  #{summary_line(h)}" }
        rows << "  ... and #{list.size - 200} more" if list.size > 200
        "{bwhite}Territories{x} (#{list.size}):\n#{rows.join("\n")}"
      end

      def inspect_text(c, h)
        lines = ["{bwhite}#{h.name}{x} — #{Appearance::Grammar.with_article(h.type.name.downcase)} (level #{h.level})"]
        lines << h.description unless h.description.empty?
        lines << "Held by: #{h.controller ? controller_name(h.controller) : 'nobody'} (#{h.state}#{h.suspended? ? ', suspended' : ''}) since #{Time.at(h.st['since'].to_i).utc.strftime('%Y-%m-%d %H:%M')}"
        if (p = parent(h))
          lines << "Part of: #{p.name}"
        end
        kids = children(h)
        lines << "Subdivisions: #{kids.map(&:name).join(', ')}" unless kids.empty?
        enclaves = kids.select { |k| k.controller && k.controller != h.controller }
        lines << "Held by others within it: #{enclaves.map { |k| "#{k.name} (#{controller_name(k.controller)})" }.join(', ')}" unless enclaves.empty?
        ids = room_ids(h)
        lines << "Extent: #{ids.size} place#{'s' unless ids.size == 1}#{h.areas.empty? ? '' : " (#{h.areas.map { |a| world.areas[a.to_s]&.name || a }.join(', ')})"}#{h.zones.empty? ? '' : " (zones #{h.zones.join(', ')})"}"
        lines << "Tags: #{Array(h['tags']).join(', ')}" unless Array(h["tags"]).empty?
        st = h.stats
        lines << "Standing: " + STATS.map { |s| "#{s} #{s == 'population' ? population(h) : st[s].to_f.round(1)}" }.join(", ")
        extra = st.keys - STATS
        lines << "Also: #{extra.map { |s| "#{s} #{st[s].to_f.round(1)}" }.join(', ')}" unless extra.empty?
        if (p = h.st["pending"])
          lines << "{yellow}Being claimed by #{controller_name(p['as'])}: #{fmt_time(p['until'])}.{x}"
        end
        if (o = h.st["offer"]) && (authority?(c, h) || acts_for?(c, o["to"]) || staff?(c))
          lines << "{yellow}Offered to #{controller_name(o['to'])}#{o['price'].to_i.positive? ? " for #{money_text(o['currency'], o['price'])}" : ''} (#{fmt_time(o['until'])}).{x}"
        end
        if OPEN.include?(h.state) && !h.protected?
          missing = unmet(c, h)
          lines << (missing.empty? ? "{green}You could claim it.{x}" : "To claim it you need: #{missing.join('; ')}.")
          lines << "For sale: #{money_text(h['cost']&.[]('currency') || YamiMUD.best_effort('territory') { @engine.economy.default_currency(c.room) }, h['price'])}." if h["price"]
        end
        lines << "Policies: #{TOPICS.map { |t| "#{t} #{rule_word(rule_for(h, t))}" }.join(', ')}"
        if (spec = upkeep_spec(h)) && h.held?
          lines << "Upkeep: #{upkeep_words(h, spec)}"
        end
        lines.join("\n")
      end

      def population(h)
        world.players.count { |p| p.room && includes?(h, p.room) }
      end

      def rule_word(rule)
        word = WORDS.find { |_, v| v == rule }&.first
        return word if word

        parts = [rule["default"] || "allow"]
        parts << "allow #{rule['allow'].join('/')}" if rule["allow"]
        parts << "deny #{rule['deny'].join('/')}" if rule["deny"]
        parts << "fee #{rule['fee']['amount']}" if rule["fee"]
        parts << "royalty #{rule['royalty']['amount']}" if rule["royalty"]
        parts << "tax #{rule['tax']}" if rule["tax"]
        parts << "quota #{rule['quota']}" if rule["quota"]
        "(#{parts.join(', ')})"
      end

      def upkeep_words(h, spec)
        up = h.st["upkeep"] || {}
        bits = []
        bits << money_text(spec["currency"] || YamiMUD.best_effort("territory") { @engine.economy.default_currency(seat_room(h)) }, spec["amount"]) if spec["amount"].to_f.positive?
        bits << "#{spec['influence']} influence" if spec["influence"]
        bits << "presence every #{spec['activity']}h" if spec["activity"]
        bits << "markers #{Array(spec['markers']).map { |m| proto_name(m) }.join('/')}" if spec["markers"]
        (spec["resources"] || {}).each { |ref, n| bits << "#{n} x #{proto_name(ref)}" }
        "#{bits.join(', ')} every #{spec['every'].to_f.round(1)}h (grace #{spec['grace'].to_f.round(1)}h); next #{up['due'] ? fmt_time(up['due']) : 'not scheduled'}" \
          "#{up['arrears'].to_i.positive? ? ", {red}#{up['arrears']} unpaid{x}" : ''}"
      end

      def map_text(c, h = nil)
        room = c.room
        h ||= innermost(room)
        raise ValidationError, "No territory here; name one." unless h

        ids = room_ids(h)
        b = borders(h)
        lines = ["{bwhite}#{h.name}{x}: #{ids.size} places (* border, @ you)"]
        ids.sort.first(60).each do |rid|
          r = world.room(rid) or next
          mark = rid == room&.id ? "@" : (b.key?(rid) ? "*" : " ")
          out = b[rid] ? " -> " + b[rid].map { |d, _to, other| "#{d}#{other ? " (#{holding(other)&.name})" : ''}" }.join(", ") : ""
          lines << "  #{mark} #{ANSI.strip(r.name)}#{out}"
        end
        lines << "  ... and #{ids.size - 60} more" if ids.size > 60
        lines.join("\n")
      end

      def borders_text(h)
        b = borders(h)
        return "#{h.name} has no border: no way leads out of it." if b.empty?

        neighbours = b.values.flatten(1).filter_map { |_, _, o| o }.uniq
        lines = ["{bwhite}Borders of #{h.name}{x}: #{b.size} border place#{'s' unless b.size == 1}"]
        lines << "Neighbours: #{neighbours.map { |id| holding(id)&.name || id }.join(', ')}" unless neighbours.empty?
        b.first(40).each do |rid, outs|
          r = world.room(rid)
          lines << "  #{ANSI.strip(r&.name || rid)}: " + outs.map { |d, to, o| "#{d} to #{ANSI.strip(world.room(to)&.name || to)}#{o ? " (#{holding(o)&.name})" : ' (unclaimed)'}" }.join("; ")
        end
        lines.join("\n")
      end

      def permissions_text(c, room)
        perms = permissions_at(c, room)
        lines = ["{bwhite}What you may do here{x}"]
        perms.each { |t, (ok, why)| lines << "  #{t.ljust(12)} #{ok ? '{green}yes{x}' : "{red}no{x} — #{why}"}" }
        at(room).each do |h|
          rel = standing_with(c, h)
          lines << "#{h.name}: you are #{rel == :member ? 'one of its people' : rel}#{permit_for?(c, h, 'all') ? ', with a permit' : ''}."
        end
        lines.join("\n")
      end

      def history_text(h, n = 20)
        list = Array(h.st["history"]).last(n.to_i.clamp(1, 200)).reverse
        return "Nothing has happened to #{h.name} yet." if list.empty?

        lines = ["{bwhite}History of #{h.name}{x}"]
        list.each do |e|
          when_ = Time.at(e["t"].to_i).utc.strftime("%Y-%m-%d %H:%M")
          rest = e.except("t", "event").map { |k, v| "#{k} #{v.is_a?(String) && v.match?(/\A[a-z]+:/) && %w[by to from].include?(k) ? controller_name(v) : (v.is_a?(Hash) ? v.to_json : v)}" }
          lines << "  #{when_}  #{e['event']}  #{rest.join(', ')}"
        end
        lines.join("\n")
      end

      def treasury_text(c, h)
        eco = @engine.economy
        acct = treasury_account(h)
        bal = YamiMUD.best_effort("territory: treasury") { eco.ledger.balances(acct) } || {}
        lines = ["{bwhite}Treasury of #{h.name}{x}"]
        if bal.empty?
          lines << "  It is empty."
        else
          bal.each { |cur, n| lines << "  #{money_text(cur, n)}" }
        end
        lines << "Anyone may pay in ('territory treasury #{h.id} deposit <amount>'); #{authority?(c, h) ? 'you may take out (withdraw)' : 'those who govern it may take out'}."
        lines.join("\n")
      end

      # -- the Studio and the scripting API ---------------------------------------------------------

      def holding_h(h, detail: false)
        out = { "id" => h.id, "name" => h.name, "type" => h.type.id, "level" => h.level, "state" => h.state, "controller" => h.controller,
                "holder" => h.controller ? controller_name(h.controller) : nil, "parent" => h.parent_id, "founded" => h.founded?,
                "protected" => h.protected?, "suspended" => h.suspended?, "rooms" => h.own_rooms.size, "areas" => h.areas, "zones" => h.zones,
                "origin" => h.defn&.origin || "founded" }
        return out unless detail

        out.merge("description" => h.description, "room_ids" => room_ids(h).first(5000), "stats" => h.stats,
                  "policies" => TOPICS.to_h { |t| [t, rule_for(h, t)] }, "own_policies" => h.st["policies"] || {},
                  "upkeep" => h.st["upkeep"], "upkeep_spec" => upkeep_spec(h), "officers" => h.st["officers"] || [],
                  "permits" => h.st["permits"] || {}, "pending" => h.st["pending"], "offer" => h.st["offer"],
                  "history" => Array(h.st["history"]).last(100).reverse, "children" => children(h).map(&:id),
                  "borders" => borders(h).transform_values { |l| l.map { |d, to, o| { "dir" => d, "to" => to, "territory" => o } } },
                  "transitions" => transitions(h.state), "treasury" => h.treasury)
      end

      # Every problem with the territories in force: invalid references,
      # overlaps at one level, children outside their parents,
      # disconnected contiguous territories, founded territories whose
      # type is gone. [{territory, problem, severity}]
      def validate
        out = @defs.problems.map { |p| { "territory" => nil, "problem" => p, "severity" => "error" } }
        @dormant.each { |id| out << { "territory" => id, "problem" => "its type no longer exists: it is dormant", "severity" => "warning" } }
        seen = {}
        holdings.each do |h|
          ids = room_ids(h)
          missing = h.own_rooms.reject { |r| world.room(r) }
          out << { "territory" => h.id, "problem" => "no such rooms: #{missing.first(10).join(', ')}", "severity" => "error" } unless missing.empty?
          (h.areas.reject { |a| world.areas[a] }).each { |a| out << { "territory" => h.id, "problem" => "no area #{a}", "severity" => "error" } }
          (h.zones.reject { |z| world.geography.key?(z) }).each { |z| out << { "territory" => h.id, "problem" => "no zone #{z}", "severity" => "error" } }
          ids.each do |r|
            key = [h.level, r]
            if (other = seen[key]) && other != h.id
              out << { "territory" => h.id, "problem" => "shares #{r} with #{other} at level #{h.level}", "severity" => "error" }
            else
              seen[key] = h.id
            end
          end
          if (p = parent(h))
            outside = ids.reject { |r| (rm = world.room(r)) && includes?(p, rm) }
            out << { "territory" => h.id, "problem" => "#{outside.size} places outside #{p.id}: #{outside.first(5).join(', ')}", "severity" => "error" } unless outside.empty?
          end
          if h["contiguous"] && !connected?(ids)
            out << { "territory" => h.id, "problem" => "not contiguous (its places don't connect)", "severity" => "warning" }
          end
          if HELD.include?(h.state) && h.controller.nil?
            out << { "territory" => h.id, "problem" => "#{h.state} but held by nobody", "severity" => "error" }
          end
          if h.state == "pending" && !h.st["pending"]
            out << { "territory" => h.id, "problem" => "pending with no claim in progress", "severity" => "error" }
          end
        end
        out
      end

      # Staff mend what validate finds in a territory's state: pending
      # with no claim (unclaimed), held by nobody (unclaimed), rooms that
      # no longer exist (dropped). Returns what was done.
      def repair!(by, h)
        done = []
        missing = h.own_rooms.reject { |r| world.room(r) }
        unless missing.empty?
          h.st["rooms_add"] = Array(h.st["rooms_add"]) - missing
          h.st.dig("def", "rooms")&.reject! { |r| missing.include?(r) }
          done << "dropped #{missing.size} missing rooms"
          reindex!
        end
        if HELD.include?(h.state) && h.controller.nil?
          change_state!(h, "unclaimed", by: by, why: "repair: held by nobody", force: true)
          done << "unclaimed (held by nobody)"
        end
        if h.state == "pending" && !h.st["pending"]
          change_state!(h, "unclaimed", by: by, why: "repair: pending with no claim", force: true)
          done << "unclaimed (pending with no claim)"
        end
        history!(h, "repaired", by: actor_ref(by), why: done.join("; ")) unless done.empty?
        dirty!(h)
        done
      end
    end
  end
end
