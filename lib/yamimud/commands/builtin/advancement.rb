# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Equipment advancement (docs/ADVANCEMENT.md). `enhance` (the 0.13
      # command) gains inspect, requirements, preview and transfer; these
      # add `resonance` and `advancement` (names from gear.advancement_commands).
      module AdvancementCommands
        module_function

        def register(r, names = {})
          res = (names["resonance"] || "resonance").to_s
          adv = (names["advancement"] || "advancement").to_s
          r.register(res, aliases: Array(names["resonance_aliases"]).map(&:to_s), priority: 30, category: "equipment",
                          usage: "#{res} [bonuses|<category>]",
                          help: "Equipment resonance: the points your equipped items add up to, and the bonuses they unlock.") { |ctx| resonance(ctx) }
          r.register(adv, aliases: Array(names["advancement_aliases"]).map(&:to_s), priority: 30, category: "equipment",
                          usage: "#{adv} [resources | absorb <item> [into <item>] | deposit <n> <resource> into <item> | " \
                                 "withdraw <n> <resource> from <item> | convert <n> <resource> to <resource> | experience <n> <resource>]",
                          help: <<~HELP.strip) { |ctx| advancement(ctx) }
                            Your advanced equipment and progression resources.
                              #{adv}                              advanced items you carry, and your resources
                              #{adv} resources                    balances: yours and what your items store
                              #{adv} absorb <item> [into <item>]  use up an item that holds resources
                              #{adv} deposit <n> <res> into <item> | withdraw <n> <res> from <item>
                              #{adv} convert <n> <res> to <res>   where the game allows it
                              #{adv} experience <n> <res>         experience into a resource (where the game allows it)
                          HELP
        end

        # (1.0.0) equipment ranks: docs/ADVANCEMENT.md#equipment-ranks
        def register_ranks(r, names = {})
          rk = (names["ranks"] || "ranks").to_s
          r.register(rk, aliases: Array(names["ranks_aliases"]).map(&:to_s), priority: 30, category: "equipment",
                         usage: "#{rk} [<companion or mount> | top [<rank>]]",
                         help: "Your armor and weapon ranks: scores, what counts, the next rank; a companion's or mount's; the best in the game.") { |ctx| ranks(ctx) }
        end

        def sys(ctx) = Equipment.sys(ctx)
        def guarded(ctx, &) = Equipment.guarded(ctx, &)
        def carried(ctx, spec) = Equipment.carried(ctx, spec)
        def n(v) = Equipment.n(v)

        # -- enhance (sub-commands) ------------------------------------------------------------

        # enhance inspect|requirements|preview|transfer ..., or nil.
        def enhance_sub(ctx)
          case ctx.arg(0)&.downcase
          when "inspect" then inspect(ctx)
          when "requirements", "reqs", "require" then requirements(ctx)
          when "preview" then preview(ctx)
          when "transfer" then transfer(ctx)
          else return false
          end
          true
        end

        # "<item> <track words> [at <provider or service>]"
        def item_and_track(ctx, words)
          g = sys(ctx)
          text = words.join(" ")
          at = nil
          if (m = text.match(/\A(.+?)\s+(?:at|with|from)\s+(.+)\z/i))
            text = m[1]
            at = m[2]
          end
          parts = text.split
          ctx.usage! if parts.size < 2
          # the longest item spec that is something carried, the rest the track
          (parts.size - 1).downto(1) do |k|
            item = Targeting.find(ctx.actor.items, parts.first(k).join(" ")) or next
            t = g.defs.find(:enhancement, parts.drop(k).join(" ")) or next
            return [item, t, at]
          end
          item = carried(ctx, parts.first)
          ctx.fail!("There is no enhancement #{parts.drop(1).join(' ')}.")
          [item, nil, at]
        end

        def advance(ctx)
          g = sys(ctx)
          item, t, at = item_and_track(ctx, ctx.argv)
          svc = nil
          if at
            svc = g.find_service(ctx.actor, t, at) or ctx.fail!("Nobody here offers #{at} for #{t.name}.")
          end
          guarded(ctx) { g.advance(ctx.actor, item, t.id, service: svc) }
        end

        def inspect(ctx)
          g = sys(ctx)
          ctx.require_args!(2)
          item = carried(ctx, ctx.argv.drop(1).join(" "))
          v = g.view(item)
          lines = ["{bwhite}#{item.name}{x}"]
          summary = g.advancement_summary(item)
          lines << (summary.empty? ? "No advancement yet." : "Advancement:")
          summary.each { |s| lines << "  #{s['name']} #{s['level']}/#{s['max']}#{s['tier'] ? " (#{s['tier']})" : ''}" }
          tracks = g.tracks_for(item)
          lines << "Can take: #{tracks.map(&:name).join(', ')}" unless tracks.empty?
          stored = g.balances(item)
          lines << "Stores: #{stored.map { |r, a| "#{n(a)} #{g.defs.adv_resource(r)&.name || r}" }.join(', ')}" unless stored.empty?
          cap = (g.item_adv(item)["store"] || {})
          lines << "Can store: #{cap.map { |r, a| "#{n(a)} #{r == '*' ? 'of any resource' : (g.defs.adv_resource(r)&.name || r)}" }.join(', ')}" unless cap.empty?
          lines << "Protection: #{v.armor['protection'].map { |p, a| "#{p} #{n(a)}" }.join(', ')}" if v.armor && !v.armor["protection"].to_h.empty?
          if v.weapon
            v.weapon["profiles"].each { |name, p| lines << "#{name.capitalize}: damage #{Array(p['damage']).map { |x| n(x) }.join('-')}" if p["damage"] }
          end
          lines << "Durability: #{n(v.durability)}/#{n(v.max_durability)}" if v.max_durability
          ctx.reply(lines.join("\n"))
        end

        def requirements(ctx)
          g = sys(ctx)
          item, t, at = item_and_track(ctx, ctx.argv.drop(1))
          svc, provider = service_for(ctx, g, item, t, at)
          problems, q, = g.advancement_check(ctx.actor, item, t, service: svc, provider: provider)
          ctx.reply(quote_lines(g, item, t, q, svc, provider, problems).join("\n"))
        end

        # The service an advancement would use: the one asked for, or one
        # found here when the next level needs one (as `enhance` does).
        def service_for(ctx, g, item, t, at)
          return g.find_service(ctx.actor, t, at) if at

          g.needs_service?(t, g.enhancement_level(item, t.id) + 1) ? g.find_service(ctx.actor, t) : nil
        end

        def quote_lines(g, item, t, q, svc, provider, problems)
          lines = ["{bwhite}#{item.name}: #{t.name} #{q['current']} -> #{q['level']}{x} (most #{q['max']})"]
          lines << "Tier: #{q['tier']['name']}#{q['tier']['description'] ? " — #{q['tier']['description']}" : ''}" if q["tier"]
          lines << "Chance: #{(q['chance'] * 100).round}%#{q['chance'] < 1 ? "; on failure: #{q['on_failure'].tr('_', ' ')}" : ''}"
          mats = q["materials"].map { |i| g.input_label(i) }
          lines << "Materials: #{mats.join(', ')}" unless mats.empty?
          lines << "Cost: #{q['money'].map { |c, a| YamiMUD.best_effort('format') { g.engine.economy.fmt(c, a) } || "#{a} #{c}" }.join(', ')}" unless q["money"].empty?
          res = q["resources"].map { |r, a| "#{n(a)} #{g.defs.adv_resource(r)&.name || r}" }
          lines << "Resources: #{res.join(', ')}" unless res.empty?
          lines << "Takes: #{q['costs'].map { |r, a| "#{n(a)} #{r}" }.join(', ')}" unless q["costs"].empty?
          lines << "Service: #{svc.name}#{provider && !provider.is_a?(Character) ? " (#{provider.name})" : ''}" if svc
          lines << (problems.empty? ? "{green}You can do this now.{x}" : "{yellow}#{problems.join("\n")}{x}")
          lines
        end

        def preview(ctx)
          g = sys(ctx)
          item, t, at = item_and_track(ctx, ctx.argv.drop(1))
          ctx.fail!("#{item.name} is at the most #{t.name} already.") if g.enhancement_level(item, t.id) >= g.track_max(t)
          svc, provider = service_for(ctx, g, item, t, at)
          problems, q, = g.advancement_check(ctx.actor, item, t, service: svc, provider: provider)
          pv = g.advancement_preview(item, t)
          lines = quote_lines(g, item, t, q, svc, provider, problems)
          lines << "{bwhite}Before -> after{x}"
          diff_lines(pv["before"], pv["after"]).each { |l| lines << "  #{l}" }
          ctx.reply(lines.join("\n"))
        end

        def diff_lines(a, b, pre = "")
          out = []
          (a.keys | b.keys).each do |k|
            x = a[k]
            y = b[k]
            next if x == y || k == "level"

            if (x.is_a?(Hash) || x.nil?) && (y.is_a?(Hash) || y.nil?) && !(x.nil? && y.nil?)
              out.concat(diff_lines(x || {}, y || {}, "#{pre}#{k}."))
            elsif x.is_a?(Array) && x.all?(Hash) && y.is_a?(Array)
              out << "#{pre}#{k}: changed"
            else
              out << "#{pre}#{k}: #{fmt(x)} -> #{fmt(y)}"
            end
          end
          out
        end

        def fmt(v) = v.is_a?(Array) ? v.map { |x| fmt(x) }.join("-") : (v.is_a?(Numeric) ? n(v) : v.to_s)

        # enhance transfer <track> from <item> to <item> [confirm]
        def transfer(ctx)
          g = sys(ctx)
          text = ctx.argv.drop(1).join(" ")
          m = text.match(/\A(.+?)\s+from\s+(.+?)\s+to\s+(.+?)(\s+confirm)?\z/i) or ctx.fail!("Usage: enhance transfer <enhancement> from <item> to <item> [confirm]")
          t = g.defs.find(:enhancement, m[1]) or ctx.fail!("There is no enhancement #{m[1]}.")
          src = carried(ctx, m[2])
          dst = carried(ctx, m[3])
          problems = g.transfer_check(ctx.actor, src, dst, t)
          ctx.fail!(problems.first) unless problems.empty?

          q = g.transfer_quote(src, dst, t)
          desc = "#{t.name}: #{src.name} gives #{q['moved']} level(s); #{dst.name} goes from #{q['to_before']} to #{q['to_after']}" \
                 "#{q['lost'].positive? ? " (#{q['lost']} lost in the transfer)" : ''}#{q['wasted'].positive? ? " (#{q['wasted']} beyond the most)" : ''}" \
                 "#{q['fee'].empty? ? '' : "; fee #{q['fee'].map { |c, a| "#{a} #{c}" }.join(', ')}"}" \
                 "#{q['resources'] ? "; stored resources move#{q['resource_loss'].positive? ? " (#{(q['resource_loss'] * 100).round}% lost)" : ''}" : ''}" \
                 "#{q['destroy_source'] ? "; {red}#{src.name} is destroyed{x}" : ''}."
          return ctx.reply("#{desc}\nType the same with 'confirm' at the end to do it.") unless m[4]

          guarded(ctx) { g.transfer_advancement(ctx.actor, src, dst, t.id) }
          ctx.reply("Done. #{desc}")
        end

        # -- ranks ---------------------------------------------------------------------------------

        def ranks(ctx)
          g = sys(ctx)
          tracks = g.defs.all(:rank)
          ctx.fail!("This game has no equipment ranks.") unless g.ranks_on?

          words = ctx.argv
          return ranks_top(ctx, g, words.drop(1).join(" ")) if words.first&.downcase == "top"

          who = ctx.actor
          unless words.empty?
            who = ctx.find_target(words.join(" "), where: %i[room]) or ctx.fail!("You don't see that here.")
            ctx.fail!("#{who.name} isn't yours to look over.") unless rank_viewable?(ctx, g, who)
          end
          g.refresh(who) unless g.state(who).fresh
          f = ctx.engine.presentation.format_for(ctx.session || ctx.actor)
          info = g.ranks(who)
          ctx.fail!("#{who.equal?(ctx.actor) ? 'You have' : "#{who.name} has"} no equipment ranks.") if info.empty?

          parts = [f.header(who.equal?(ctx.actor) ? "Equipment ranks" : "Equipment ranks: #{who.name}")]
          info.each do |tid, i|
            t = g.defs.rank(tid) or next
            parts << ""
            parts << "#{f.c(:subheading, t.name)}: #{g.rank_label(t, i['rank'])}  #{f.c(:dim, "score #{g.fmt_score(i['score'])}")}"
            if i["next"]
              parts << "  #{f.bar(i['score'], i['next_at'], label: "to #{g.rank_name(t, i['next'])}:")}"
            end
            rows = if t["measures"] == "weapon"
                     Array(i["weapons"]).map { |w| [w["name"], g.rank_label(t, w["rank"]), g.fmt_score(w["score"])] }
                   else
                     Array(i["items"]).map { |x| [x["name"], g.fmt_score(x["score"]), x["weight"] == 1 ? "" : "x#{n(x['weight'])}", g.fmt_score(x["adds"])] }
                   end
            parts << f.table(rows, headers: t["measures"] == "weapon" ? %w[Weapon Rank Score] : %w[Item Score Weight Adds]) unless rows.empty?
          end
          board = tracks.values.any? { |t| t["leaderboard"] }
          parts += ["", f.hint("'ranks top' for the best in the game.")] if board
          ctx.reply(f.lines(*parts))
        end

        # Yourself, your companions, a mount you own or ride; staff: anyone.
        def rank_viewable?(ctx, g, who)
          return false unless YamiMUD::Gear.holder?(who) && !who.is_a?(Item)
          return true if who.equal?(ctx.actor) || ctx.can?("build")

          cs = ctx.engine.companions
          return true if YamiMUD.best_effort("ranks: owner") { cs.respond_to?(:owner_of) && cs.owner_of(who).equal?(ctx.actor) }

          vs = ctx.engine.vehicles
          YamiMUD.best_effort("ranks: mount") { vs.enabled? && (vs.vehicle_of(ctx.actor).equal?(who) || vs.owner?(ctx.actor, who)) } ? true : false
        end

        def ranks_top(ctx, g, word)
          list = g.defs.all(:rank).values.select { |t| t["leaderboard"] }
          ctx.fail!("This game keeps no rank leaderboard.") if list.empty?
          unless word.empty?
            t = g.defs.find(:rank, word) or ctx.fail!("There is no #{word} rank.")
            ctx.fail!("#{t.name} has no leaderboard.") unless t["leaderboard"]
            list = [t]
          end
          f = ctx.engine.presentation.format_for(ctx.session || ctx.actor)
          parts = [f.header("Best equipment", "best scores reached")]
          list.each do |t|
            rows = g.rank_leaderboard(t.id).each_with_index.map do |x, n|
              me = x["name"] == ctx.actor.name
              ["#{n + 1}.", me ? f.c(:emphasis, x["name"]) : x["name"], g.rank_label(t, x["rank"]), g.fmt_score(x["score"])]
            end
            parts += ["", f.subheader(t.name)]
            parts << (rows.empty? ? f.c(:dim, "  No one yet.") : f.table(rows, headers: %w[# Name Rank Score], align: %i[r l l r]))
          end
          ctx.reply(f.lines(*parts))
        end

        # -- resonance -----------------------------------------------------------------------------

        def resonance(ctx)
          g = sys(ctx)
          a = ctx.actor
          g.refresh(a) unless g.state(a).fresh
          info = g.resonance(a)
          cats = g.defs.all(:resonance)
          ctx.fail!("This game has no equipment resonance.") if cats.empty?

          which = ctx.args.to_s.strip.downcase
          bonuses = which == "bonuses"
          list = which.empty? || bonuses ? cats.values : [g.defs.find(:resonance, which) || ctx.fail!("There is no resonance #{which}.")]
          lines = []
          list.each do |c|
            i = info[c.id]
            pts = i ? i["points"] : 0
            lines << "{bwhite}#{c.name}{x}: #{n(pts)} points#{i && !i['active'] ? " {yellow}(inactive: #{i['why']}){x}" : ''}"
            Array(i&.[]("items")).each { |x| lines << "  #{x['name']}: #{n(x['points'])}#{x['weight'] == 1 ? '' : " x#{n(x['weight'])}"}" }
            c["thresholds"].each do |k, b|
              on = Array(i&.[]("thresholds")).include?(k)
              next unless bonuses || on || k == i&.[]("next") || i.nil? && k == c["thresholds"].keys.first

              what = b["name"] || [mods_text(b["mods"]), Array(b["unlocks"]).join(', ')].reject(&:empty?).join("; ")
              lines << "  #{on ? '{green}*' : ' '} #{k}: #{what}#{on ? '{x}' : ''}"
            end
            if (pr = c["progressive"])
              lines << "  every #{n(pr['every'])} points: #{mods_text(pr['mods'])}#{i && i['steps'].positive? ? " (now x#{i['steps']})" : ''}"
            end
          end
          ctx.reply(lines.join("\n"))
        end

        def mods_text(mods)
          Array(mods).map { |m| "#{m['stat'] || m['resource']} #{m['op'] == 'percent' ? "#{n(m['value'])}%" : "#{m['value'].to_f.negative? ? '' : '+'}#{n(m['value'])}"}" }.join(", ")
        end

        # -- advancement -----------------------------------------------------------------------------

        def advancement(ctx)
          g = sys(ctx)
          a = ctx.actor
          case ctx.arg(0)&.downcase
          when nil then overview(ctx, g, a)
          when "resources", "balance", "balances" then resources(ctx, g, a)
          when "absorb", "use"
            m = ctx.argv.drop(1).join(" ").match(/\A(.+?)(?:\s+into\s+(.+))?\z/i) or ctx.usage!
            item = carried(ctx, m[1])
            into = m[2] ? carried(ctx, m[2]) : a
            got = guarded(ctx) { g.absorb(a, item, into: into) }
            ctx.reply("You absorb #{item.name}: #{got.map { |r, x| "#{n(x)} #{g.defs.adv_resource(r)&.name || r}" }.join(', ')}#{into.equal?(a) ? '' : " into #{into.name}"}.")
          when "deposit", "store"
            m = ctx.argv.drop(1).join(" ").match(/\A([\d.]+)\s+(.+?)\s+(?:into|in)\s+(.+)\z/i) or ctx.usage!
            r = g.defs.find(:adv_resource, m[2]) or ctx.fail!("There is no #{m[2]}.")
            item = carried(ctx, m[3])
            got = guarded(ctx) { g.transfer_resource(a, a, item, r.id, m[1].to_f) }
            ctx.reply("You store #{n(got)} #{r.name} in #{item.name}.")
          when "withdraw", "take"
            m = ctx.argv.drop(1).join(" ").match(/\A([\d.]+)\s+(.+?)\s+from\s+(.+)\z/i) or ctx.usage!
            r = g.defs.find(:adv_resource, m[2]) or ctx.fail!("There is no #{m[2]}.")
            item = carried(ctx, m[3])
            got = guarded(ctx) { g.transfer_resource(a, item, a, r.id, m[1].to_f) }
            ctx.reply("You draw #{n(got)} #{r.name} from #{item.name}.")
          when "convert"
            m = ctx.argv.drop(1).join(" ").match(/\A([\d.]+)\s+(.+?)\s+(?:to|into)\s+(.+)\z/i) or ctx.usage!
            from = g.defs.find(:adv_resource, m[2]) or ctx.fail!("There is no #{m[2]}.")
            to = g.defs.find(:adv_resource, m[3]) or ctx.fail!("There is no #{m[3]}.")
            got = guarded(ctx) { g.convert_resource(a, from.id, to.id, m[1].to_f) }
            ctx.reply("You turn #{n(m[1].to_f)} #{from.name} into #{n(got)} #{to.name}.")
          when "experience", "xp"
            m = ctx.argv.drop(1).join(" ").match(/\A([\d.]+)\s+(.+)\z/i) or ctx.usage!
            r = g.defs.find(:adv_resource, m[2]) or ctx.fail!("There is no #{m[2]}.")
            got = guarded(ctx) { g.convert_experience(a, r.id, m[1].to_f) }
            ctx.reply("You turn experience into #{n(got)} #{r.name}.")
          else ctx.usage!
          end
        end

        def overview(ctx, g, a)
          lines = ["{bwhite}Advanced equipment{x}"]
          items = a.items.select { |i| !g.advancement_summary(i).empty? }
          lines << "  (none)" if items.empty?
          items.each do |i|
            s = g.advancement_summary(i).map { |x| "#{x['name']} #{x['level']}#{x['tier'] ? " (#{x['tier']})" : ''}" }
            lines << "  #{i.name}#{Gear::ItemData.worn?(i) ? ' {dim}(worn){x}' : ''}: #{s.join(', ')}"
          end
          ctx.reply((lines + resource_lines(g, a)).join("\n"))
        end

        def resources(ctx, g, a) = ctx.reply(resource_lines(g, a).join("\n"))

        def resource_lines(g, a)
          defs = g.defs.all(:adv_resource)
          return [] if defs.empty?

          lines = ["{bwhite}Resources{x}"]
          defs.each_value do |r|
            have = g.resource_balance(a, r.id)
            cap = g.resource_capacity(a, r.id)
            lines << "  #{r.name}: #{n(have)}#{cap ? " / #{n(cap)}" : ''}"
          end
          a.items.each do |i|
            b = g.balances(i)
            next if b.empty?

            lines << "  in #{i.name}: #{b.map { |r, x| "#{n(x)} #{g.defs.adv_resource(r)&.name || r}" }.join(', ')}"
          end
          lines
        end
      end
    end
  end
end
