# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Equipment ascension (1.0.0, docs/ASCENSION.md): ascension,
      # ascend, specializations, specialize and revert (names from
      # gear.ascension_commands). Every change is previewed first and done
      # with 'confirm'; a confirmation is used once, so a repeated command
      # never ascends, specializes or reverts twice. NPCs, dialogue and
      # services call the same operations (api.gear.ascend, specialize,
      # unspecialize, revert).
      module AscensionCommands
        module_function

        CONFIRM_TTL = 300

        def register(r, names = {})
          nm = ->(k) { (names[k] || k).to_s }
          al = ->(k) { Array(names["#{k}_aliases"]).map(&:to_s) }
          reg = ->(k, usage, help, &blk) { r.register(nm.(k), aliases: al.(k), priority: 30, category: "equipment", usage: usage, help: help, &blk) }
          reg.("ascension", "#{nm.('ascension')} [<item> | preview <item> [<track>]]",
               "Ascended equipment: tiers, capacities and specializations; what the next tier needs and gives.") { |ctx| ascension(ctx) }
          reg.("ascend", "#{nm.('ascend')} <item> [<track>] [at <who|service>] [confirm]",
               "Ascend an item to its next tier (shows what it takes; add 'confirm' to do it).") { |ctx| ascend(ctx) }
          reg.("specializations", "#{nm.('specializations')} [<item>]",
               "Specializations ascended equipment can take, and which suit an item.") { |ctx| specializations(ctx) }
          reg.("specialize", "#{nm.('specialize')} <item> <specialization> [replacing <other>] [at <who|service>] [confirm] | " \
                             "#{nm.('specialize')} preview <item> <specialization> | #{nm.('specialize')} remove <item> [<specialization>] [confirm]",
               "Give ascended equipment a specialization (or improve, replace or remove one).") { |ctx| specialize(ctx) }
          reg.("revert", "#{nm.('revert')} <item> [all] [confirm] | #{nm.('revert')} preview <item> [all]",
               "Undo an item's ascension a tier (or all of it): what is kept, removed and given back first.") { |ctx| revert(ctx) }
        end

        def sys(ctx)
          g = Equipment.sys(ctx)
          ctx.fail!("This game has no equipment ascension.") if g.ascension_tracks.empty? || !g.ascension_on?
          g
        end

        def guarded(ctx, &) = Equipment.guarded(ctx, &)
        def fmt(ctx) = Equipment.fmt(ctx)
        def n(v) = Equipment.n(v)
        def roman(r) = Gear::Ascension.roman(r)

        # Strips "confirm" from the end: [words, confirmed?]
        def confirm_split(words)
          w = words.dup
          ok = w.last&.casecmp?("confirm") ? (w.pop && true) : false
          [w, ok]
        end

        # [item, rest words]: the longest leading words that name something carried.
        def item_and_rest(ctx, words)
          ctx.usage! if words.empty?
          words.size.downto(1) do |k|
            item = Targeting.find(ctx.actor.items, words.first(k).join(" ")) or next
            return [item, words.drop(k)]
          end
          ctx.fail!("You aren't carrying #{words.join(' ')}.")
        end

        # "... at <service>": [words, service words or nil]
        def at_split(words)
          i = words.rindex { |w| %w[at with from].include?(w.downcase) }
          i && i.positive? && i < words.size - 1 ? [words.first(i), words.drop(i + 1).join(" ")] : [words, nil]
        end

        # A confirmation waits, keyed by what it is for, bound to exactly
        # what was shown: the operation, the item's state, the definitions'
        # version, the service and provider, what is replaced, the costs and
        # the refunds (a fingerprint). Used once; if anything differs when it
        # is confirmed, it is dropped and a new preview is needed.
        def pending(ctx) = (ctx.actor.instance_variable_get(:@asc_pending) || ctx.actor.instance_variable_set(:@asc_pending, {}))

        def fingerprint(g, item, *terms)
          state = Gear.plain((item.gear || {}).except("hist"))
          Digest::SHA256.hexdigest(JSON.generate(Gear.plain([g.defs.version, item.id, item.proto_id, ItemData.qty(item), state, terms])))
        end

        def offer!(ctx, key, fp)
          p = pending(ctx)
          p.delete_if { |_, (_, at)| at < Time.now.to_f - CONFIRM_TTL }
          p[key] = ["cmd:#{SecureRandom.hex(8)}", Time.now.to_f, fp]
        end

        def take!(ctx, key, fp, again)
          op, at, want = pending(ctx).delete(key)
          ctx.fail!("Nothing to confirm: look at it first with '#{again}'.") unless op && at >= Time.now.to_f - CONFIRM_TTL
          ctx.fail!("Something has changed since you looked (the item, the cost, who would do it or what you get back): look again with '#{again}'.") unless want == fp
          op
        end

        ItemData = Gear::ItemData

        def money_text(g, h) = h.map { |c, a| YamiMUD.best_effort("format") { g.engine.economy.fmt(c, a) } || "#{a} #{c}" }.join(", ")

        # -- ascension ---------------------------------------------------------------------------

        def ascension(ctx)
          g = sys(ctx)
          words = ctx.argv
          return overview(ctx, g) if words.empty?
          return preview(ctx, g, words.drop(1)) if words.first.casecmp?("preview")

          item, = item_and_rest(ctx, words)
          detail(ctx, g, item)
        end

        def overview(ctx, g)
          f = fmt(ctx)
          items = ctx.actor.items.select { |i| g.gear?(i) && (g.view(i).ascension || g.ascendable?(i)) }
          ctx.fail!("You carry nothing that can ascend.") if items.empty?

          rows = items.map do |i|
            v = g.view(i)
            a = v.ascension || {}
            cap = (a["capacity"] || {})["attributes"]
            specs = v.specializations.keys.map { |s| g.defs.specialization(s)&.name || s }.join(", ")
            [i.name, g.ascension_label(i) || f.c(:dim, g.unascended_name), cap ? "#{a.dig('used', 'attributes')}/#{cap}" : "", specs]
          end
          ctx.reply(f.lines(f.header("Ascension"), f.table(rows, headers: %w[Item Tier Attributes Specialization]), "",
                            f.hint("'ascension <item>' for one; 'ascension preview <item>' for its next tier.")))
        end

        def detail(ctx, g, item)
          f = fmt(ctx)
          v = g.view(item)
          a = v.ascension or ctx.fail!("#{item.name} can't ascend.")
          parts = [f.header(item.name, g.ascension_label(item) || g.unascended_name)]
          (a["tracks"] || {}).each do |tid, x|
            t = g.defs.enhancement(tid)
            parts << "#{f.c(:subheading, x['track_name'])}: #{x['name']} (#{x['tier']} of #{x['max']})"
            nxt = t && g.ascension_tier_def(t, x["tier"] + 1)
            parts << "  next: #{nxt['name']} #{f.hint("('ascension preview #{item.name.split.last}' for what it takes)")}" if nxt
            if t && x["tier"].positive?
              pol = g.reversion_policy(t)
              parts << "  #{pol['allowed'] ? 'can be undone (revert)' : 'permanent'}"
            end
          end
          cap = a["capacity"] || {}
          unless cap.empty?
            parts << "" << f.subheader("Capacity")
            parts << f.table(cap.map { |k, lim| [k.capitalize, "#{a.dig('used', k).to_i}/#{lim}"] })
          end
          specs = a["specs"] || {}
          unless specs.empty?
            parts << "" << f.subheader("Specializations")
            specs.each { |_, s| parts << "  #{s['name']}#{s['rank'] > 1 ? " #{roman(s['rank'])}" : ''}#{s['active'] ? '' : f.c(:warn, " (dormant: #{s['why']})")}" }
          end
          (a["dormant"] || {}).each { |k, l| parts << f.c(:warn, "Dormant #{k}: #{l.uniq.join(', ')}") unless l.empty? || k == "specialized" }
          ctx.reply(f.lines(*parts))
        end

        def preview(ctx, g, words)
          item, rest = item_and_rest(ctx, words)
          t = rest.empty? ? g.ascension_track_for(item) : (g.defs.find(:enhancement, rest.join(" ")) || ctx.fail!("There is no #{rest.join(' ')}."))
          ctx.fail!("#{item.name} can't ascend.") unless t && Gear.ascension_track?(t)
          ctx.fail!("#{item.name} is at #{t.name}'s highest tier already.") if g.enhancement_level(item, t.id) >= g.track_max(t)

          svc, provider = AdvancementCommands.service_for(ctx, g, item, t, nil)
          problems, q, = g.advancement_check(ctx.actor, item, t, service: svc, provider: provider)
          lines = AdvancementCommands.quote_lines(g, item, t, q, svc, provider, problems)
          lines.insert(1, "Ascension: #{g.ascension_tier_label(t, g.ascension_tier(item, t))} -> #{q.dig('ascension', 'name') || g.ascension_tier_label(t, g.ascension_tier_at(t, q['level']))}")
          before = g.view(item)
          pv = g.advancement_preview(item, t)
          lines << "{bwhite}Before -> after{x}"
          AdvancementCommands.diff_lines(pv["before"], pv["after"]).each { |l| lines << "  #{l}" }
          after = after_view(g, item, { t.id => q["level"] })
          cap_lines(before, after).each { |l| lines << "  #{l}" }
          ctx.reply(lines.join("\n"))
        end

        # A throwaway copy of an item at other track levels (never in the world).
        def after_view(g, item, levels)
          copy = Item.new(id: "#{item.id}-preview", name: item.name, proto_id: item.proto_id)
          copy.gear = Gear.deep_copy(item.gear || {})
          Gear::ItemData.change(copy) { |gd| levels.each { |t, l| l.positive? ? (gd["enh"] ||= {})[t] = l : gd["enh"]&.delete(t) } }
          Gear::ViewBuilder.new(g, g.defs).build(copy)
        end

        def cap_lines(a, b)
          ca = a.ascension&.[]("capacity") || {}
          cb = b.ascension&.[]("capacity") || {}
          out = (ca.keys | cb.keys).filter_map { |k| ca[k] == cb[k] ? nil : "#{k} capacity: #{ca[k] || '-'} -> #{cb[k] || '-'}" }
          out << "unlocks: #{(b.unlocks - a.unlocks).join(', ')}" unless (b.unlocks - a.unlocks).empty?
          out << "sockets: #{a.sockets.values.sum} -> #{b.sockets.values.sum}" if a.sockets != b.sockets
          out
        end

        # -- ascend ------------------------------------------------------------------------------

        def ascend(ctx)
          g = sys(ctx)
          words, ok = confirm_split(ctx.argv)
          words, at = at_split(words)
          item, rest = item_and_rest(ctx, words)
          t = rest.empty? ? g.ascension_track_for(item) : (g.defs.find(:enhancement, rest.join(" ")) || ctx.fail!("There is no #{rest.join(' ')}."))
          ctx.fail!("#{item.name} can't ascend.") unless t && Gear.ascension_track?(t)

          svc = nil
          if at
            svc = g.find_service(ctx.actor, t, at) or ctx.fail!("Nobody here offers #{at} for #{t.name}.")
          end
          key = "ascend:#{item.id}:#{t.id}"
          sv, provider = svc || AdvancementCommands.service_for(ctx, g, item, t, nil)
          problems, q, = g.advancement_check(ctx.actor, item, t, service: sv, provider: provider)
          fp = fingerprint(g, item, "ascend", t.id, sv&.id, g.provider_id(provider),
                           q.slice("level", "materials", "money", "resources", "costs", "chance", "on_failure", "ascension"))
          unless ok
            lines = AdvancementCommands.quote_lines(g, item, t, q, sv, provider, problems)
            lines.insert(1, "Ascension: #{g.ascension_tier_label(t, g.ascension_tier(item, t))} -> #{q.dig('ascension', 'name') || g.ascension_tier_label(t, g.ascension_tier_at(t, q['level']))}")
            if problems.empty?
              offer!(ctx, key, fp)
              lines << "Type '#{ctx.verb} #{ctx.args} confirm' to do it."
            end
            return ctx.reply(lines.join("\n"))
          end
          op = take!(ctx, key, fp, "#{ctx.verb} #{words.join(' ')}")
          guarded(ctx) { g.ascend(ctx.actor, item, t.id, service: sv ? [sv, provider] : nil, op: op) }
        end

        # -- specializations ---------------------------------------------------------------------

        def specializations(ctx)
          g = sys(ctx)
          f = fmt(ctx)
          all = g.defs.all(:specialization).values
          ctx.fail!("This game has no specializations.") if all.empty?
          return list_specs(ctx, g, f, all) if ctx.argv.empty?

          item, = item_and_rest(ctx, ctx.argv)
          rows = all.map do |s|
            ok, why = g.specialization_compatible?(item, s)
            have = g.item_specializations(item)[s.id]
            state = if have then f.c(:positive, "has #{roman(have)}#{have.to_i < (s['max_rank'] || 1) ? ' (can improve)' : ''}")
                    elsif ok then f.c(:accent, "suits it")
                    else f.c(:dim, why.to_s)
                    end
            [s.name, state]
          end
          ctx.reply(f.lines(f.header("Specializations", item.name), f.table(rows), "",
                            f.hint("'specialize preview <item> <specialization>' for what it takes.")))
        end

        def list_specs(ctx, g, f, all)
          rows = all.map do |s|
            where = Array(s["applies"]).join("/")
            [s.name, s["description"].to_s, [where.empty? ? nil : where, "#{g.ascension_tier_name(s['min_tier'] || 1)}+",
                                             (s["max_rank"] || 1) > 1 ? "ranks #{s['max_rank']}" : nil].compact.join(", ")]
          end
          ctx.reply(f.lines(f.header("Specializations"), f.table(rows, headers: %w[Name About Needs])))
        end

        def specialize(ctx)
          g = sys(ctx)
          words, ok = confirm_split(ctx.argv)
          case words.first&.downcase
          when "preview" then return spec_preview(ctx, g, words.drop(1))
          when "remove" then return spec_remove(ctx, g, words.drop(1), ok)
          end
          words, at = at_split(words)
          rep = nil
          if (i = words.index { |w| %w[replacing replace instead].include?(w.downcase) })
            rep = words.drop(i + 1).join(" ")
            rep = rep.sub(/\Aof\s+/i, "")
            words = words.first(i)
          end
          item, s = item_and_spec(ctx, g, words)
          old = rep && (g.defs.find(:specialization, rep) || ctx.fail!("There is no specialization #{rep}."))
          svc = at ? (g.find_specialization_service(ctx.actor, s, at) || ctx.fail!("Nobody here offers #{at} for #{s.name}.")) : nil
          sv, provider = svc || guarded(ctx) { g.specialization_service_pair(ctx.actor, s, nil) }
          key = "spec:#{item.id}:#{s.id}"
          unless ok
            lines = spec_lines(ctx, g, item, s, old, [sv, provider])
            return ctx.reply(lines.join("\n"))
          end
          _, q, = g.specialize_check(ctx.actor, item, s, replace: old&.id, service: sv, provider: provider)
          op = take!(ctx, key, spec_fp(g, item, s, old, sv, provider, q), "#{ctx.verb} #{words.join(' ')}")
          guarded(ctx) { g.specialize(ctx.actor, item, s.id, replace: old&.id, service: sv ? [sv, provider] : nil, op: op) }
        end

        def item_and_spec(ctx, g, words)
          ctx.usage! if words.size < 2
          (words.size - 1).downto(1) do |k|
            item = Targeting.find(ctx.actor.items, words.first(k).join(" ")) or next
            s = g.defs.find(:specialization, words.drop(k).join(" ")) or next
            return [item, s]
          end
          Equipment.carried(ctx, words.first)
          ctx.fail!("There is no specialization #{words.drop(1).join(' ')}.")
        end

        def spec_fp(g, item, s, old, sv, provider, q)
          fingerprint(g, item, "specialize", s.id, old&.id, sv&.id, g.provider_id(provider),
                      q.slice("rank", "materials", "money", "resources", "replaces", "refund"))
        end

        def spec_lines(ctx, g, item, s, old, svc, offer: true)
          sv, provider = svc || g.specialization_service_pair(ctx.actor, s, nil)
          problems, q, = g.specialize_check(ctx.actor, item, s, replace: old&.id, service: sv, provider: provider)
          lines = ["{bwhite}#{item.name}: #{s.name}#{q['current'].positive? ? " #{roman(q['current'])} -> #{roman(q['rank'])}" : ''}{x}"]
          lines << s["description"] if s["description"]
          mats = q["materials"].map { |i| g.input_label(i) }
          lines << "Materials: #{mats.join(', ')}" unless mats.empty?
          lines << "Cost: #{money_text(g, q['money'])}" unless q["money"].empty?
          lines << "Resources: #{q['resources'].map { |r, a| "#{n(a)} #{g.defs.adv_resource(r)&.name || r}" }.join(', ')}" unless q["resources"].empty?
          lines << "Service: #{sv.name}#{provider && !provider.is_a?(Character) ? " (#{provider.name})" : ''}" if sv
          unless q["replaces"].empty?
            back = refund_text(g, q["refund"])
            lines << "{yellow}Replaces: #{q['replaces'].map { |x| g.defs.specialization(x)&.name || x }.join(', ')} (lost; given back: #{back.empty? ? 'nothing' : back}){x}"
          end
          before = g.view(item)
          copy = Item.new(id: "#{item.id}-preview", name: item.name, proto_id: item.proto_id)
          copy.gear = Gear.deep_copy(item.gear || {})
          Gear::ItemData.change(copy) do |gd|
            q["replaces"].each { |x| gd["spec"]&.delete(x) }
            (gd["spec"] ||= {})[s.id] = q["rank"]
          end
          after = Gear::ViewBuilder.new(g, g.defs).build(copy)
          diff = AdvancementCommands.diff_lines(g.preview_attrs(before), g.preview_attrs(after))
          unless diff.empty?
            lines << "{bwhite}Before -> after{x}"
            diff.each { |l| lines << "  #{l}" }
          end
          if problems.empty?
            if offer
              offer!(ctx, "spec:#{item.id}:#{s.id}", spec_fp(g, item, s, old, sv, provider, q))
              lines << "{green}Type the same with 'confirm' at the end to do it.{x}"
            end
          else
            lines << "{yellow}#{problems.join("\n")}{x}"
          end
          lines
        end

        def spec_preview(ctx, g, words)
          item, s = item_and_spec(ctx, g, words)
          ctx.reply(spec_lines(ctx, g, item, s, nil, nil, offer: false).join("\n"))
        end

        def spec_remove(ctx, g, words, ok)
          item, rest = item_and_rest(ctx, words)
          have = g.item_specializations(item)
          ctx.fail!("#{item.name} has no specialization.") if have.empty?
          s = rest.empty? ? (have.size == 1 ? g.defs.specialization(have.keys.first) : nil) : g.defs.find(:specialization, rest.join(" "))
          ctx.fail!("Name the specialization to remove: #{have.keys.map { |x| g.defs.specialization(x)&.name || x }.join(', ')}.") unless s
          ctx.fail!("#{item.name} has no #{s.name}.") unless have.key?(s.id)
          key = "unspec:#{item.id}:#{s.id}"
          q = g.specialization_removal_quote(ctx.actor, item, s)
          fp = fingerprint(g, item, "unspecialize", s.id, q.slice("fee", "refund"))
          unless ok
            back = refund_text(g, q["refund"])
            lines = ["{bwhite}#{item.name}: remove #{s.name}#{have[s.id] > 1 ? " #{roman(have[s.id])}" : ''}{x}"]
            lines << "Fee: #{money_text(g, q['fee'])}" unless q["fee"].empty?
            lines << "Given back: #{back.empty? ? 'nothing' : back}"
            if s.dig("remove", "allowed") == false
              lines << "{yellow}#{s.name} can't be removed.{x}"
            else
              offer!(ctx, key, fp)
              lines << "{yellow}Type the same with 'confirm' at the end to do it.{x}"
            end
            return ctx.reply(lines.join("\n"))
          end
          op = take!(ctx, key, fp, "#{ctx.verb} remove #{words.join(' ')}")
          guarded(ctx) { g.unspecialize(ctx.actor, item, s.id, op: op) }
        end

        def refund_text(g, r)
          parts = []
          parts << r["materials"].map { |p, k| "#{k} x #{g.world.prototype(p)&.name || p}" }.join(", ") unless r["materials"].empty?
          parts << money_text(g, r["money"]) unless r["money"].empty?
          parts << r["resources"].map { |res, a| "#{n(a)} #{g.defs.adv_resource(res)&.name || res}" }.join(", ") unless r["resources"].empty?
          parts << Array(r["attachments"]).join(", ") unless Array(r["attachments"]).empty?
          lost = r["lost"] || {}
          lost_txt = Array(lost["materials"]).map { |p, k| "#{k} x #{p}" } + (lost["resources"] || {}).map { |res, a| "#{n(a)} #{g.defs.adv_resource(res)&.name || res}" }
          parts << "lost: #{lost_txt.join(', ')} (no such goods, or no room)" unless lost_txt.empty?
          parts.join("; ")
        end

        # -- revert ------------------------------------------------------------------------------

        def revert(ctx)
          g = sys(ctx)
          words, ok = confirm_split(ctx.argv)
          only_preview = words.first&.casecmp?("preview")
          words = words.drop(1) if only_preview
          full = %w[all full].include?(words.last&.downcase)
          words = words[0..-2] if full && words.size > 1
          item, rest = item_and_rest(ctx, words)
          t = rest.empty? ? nil : (g.defs.find(:enhancement, rest.join(" ")) || ctx.fail!("There is no #{rest.join(' ')}."))
          pv = g.revert_preview(ctx.actor, item, t&.id, full: full)
          key = "revert:#{item.id}:#{full}"
          fp = fingerprint(g, item, "revert", full, pv.except("problems"))
          if only_preview || !ok
            ctx.reply(revert_lines(g, item, pv).join("\n"))
            if pv["problems"].empty? && !only_preview
              offer!(ctx, key, fp)
              ctx.reply("{yellow}Type '#{ctx.verb} #{words.join(' ')}#{full ? ' all' : ''} confirm' to do it.{x}")
            end
            return
          end
          op = take!(ctx, key, fp, "#{ctx.verb} preview #{words.join(' ')}")
          guarded(ctx) { g.revert(ctx.actor, item, pv["track"], full: full, op: op) }
        end

        def revert_lines(g, item, pv)
          return ["{yellow}#{pv['problems'].join("\n")}{x}"] if pv["track"].nil?

          lines = ["{bwhite}#{item.name}: #{pv['from_name']} -> #{pv['to_name']}{x}"]
          lines << "Tiers lost: #{pv['tiers'].join(', ')}"
          back = refund_text(g, pv["refund"])
          lines << "Given back: #{back.empty? ? 'nothing' : back}"
          lines << "Fee: #{money_text(g, pv['fee'])}" unless pv["fee"].empty?
          pv["removed"].each { |k, l| lines << "{red}Removed #{k}: #{l.uniq.join(', ')}{x}" }
          pv["dormant"].each { |k, l| lines << "{yellow}Kept but dormant #{k}: #{l.uniq.join(', ')}{x}" }
          kept = pv["kept"].select { |_, v| v }.keys
          lines << "Kept: #{kept.join(', ')}" unless kept.empty?
          lines << "{yellow}#{pv['problems'].join("\n")}{x}" unless pv["problems"].empty?
          lines
        end
      end
    end
  end
end
