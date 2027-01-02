# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Equipment, item sets and crafting (Gear). Registered only when the
      # equipment system is in use; names come from the gear.commands
      # config (defaults below).
      module Equipment
        module_function

        def register(r)
          reg = ->(name, aliases, usage, help, &blk) { r.register(name, aliases: aliases, priority: 30, category: "equipment", usage: usage, help: help, &blk) }
          reg.("equipment", %w[eq worn], "equipment", "What you are wearing and wielding, slot by slot, with your item sets.") { |ctx| equipment(ctx) }
          reg.("wear", %w[wield hold equip don], "wear <item> [on <slot>]", "Wear, wield or hold something you carry.") { |ctx| wear(ctx) }
          reg.("remove", %w[unequip doff unwield], "remove <item|all>", "Take off something you are wearing or wielding.") { |ctx| remove(ctx) }
          reg.("inspect", %w[identify], "inspect <item | someone>", "Look closely at an item (what it is made of, its condition, what it does and needs) or at someone (voice, bearing, what they wear layer by layer).") { |ctx| inspect_item(ctx) }
          reg.("compare", %w[cmp], "compare <item> [<item>]", "Compare an item with what you use in its place, or two items with each other.") { |ctx| compare(ctx) }
          reg.("sets", %w[itemsets], "sets [set]", "Item sets: pieces you wear, active bonuses and the next one.") { |ctx| sets(ctx) }
          reg.("craft", %w[make forge brew], "craft <recipe> [x<count>] | craft cancel [job]", "Make something from a recipe you know, here at a suitable station.") { |ctx| craft(ctx) }
          reg.("recipes", %w[recipe], "recipes [recipe|learn <item>]", "Recipes you know, what they need, and whether you have it.") { |ctx| recipes(ctx) }
          reg.("crafting", %w[progress jobs], "crafting", "What you are making and how far along it is.") { |ctx| crafting(ctx) }
          reg.("salvage", %w[dismantle scrap], "salvage <item>", "Take an item apart for materials (and its components and attachments).") { |ctx| salvage(ctx) }
          reg.("enhance", %w[improve], "enhance <item> <enhancement> [at <who|service>] | enhance <item> remove <enhancement> | " \
                                       "enhance inspect <item> | enhance requirements <item> <enhancement> | enhance preview <item> <enhancement> | " \
                                       "enhance transfer <enhancement> from <item> to <item> [confirm]",
               "Improve an item (sharpen, reinforce, refine, ascend...): what it needs, what it would become, moving advancement between items.") { |ctx| enhance(ctx) }
          reg.("socket", %w[attach], "socket <attachment> in <item>", "Set a gem, rune or other attachment into an item.") { |ctx| socket(ctx) }
          reg.("detach", %w[unsocket], "detach <attachment> from <item>", "Take an attachment out of an item.") { |ctx| detach(ctx) }
          reg.("appraise", %w[value_of], "appraise <item>", "What an item is worth.") { |ctx| appraise(ctx) }
          reg.("split", [], "split <item> <count>", "Split a stack.") { |ctx| split(ctx) }
          r.register("gear", capability: "build", category: "building", usage: "gear <who|item> [...]",
                             help: <<~HELP.strip) { |ctx| staff(ctx) }
                               Inspect and change equipment (builders: NPCs and items in areas they build; admins: players).
                                 gear <who>                        inventory, equipment, sets, crafting
                                                                   (admins: also players not in the game)
                                 gear unique [proto [release]]     world-unique items and their claims
                                 gear <who> give <proto> [n]       make an item for them (audited)
                                 gear <who> unequip <item>         take something off them
                                 gear <who> durability <item> <n>  set an item's durability
                                 gear <who> repair <item>          repair it fully
                                 gear <who> bind <item> <mode> <id> | unbind <item>
                                 gear <who> learn <recipe> | forget <recipe>
                                 gear <who> cancel <job>           cancel a crafting job (materials returned)
                                 gear <who> loot <table> [seed]    generate loot into their inventory
                                 gear <item>                       an item in detail (any item here or carried)
                             HELP
        end

        def sys(ctx)
          g = ctx.engine.gear
          ctx.fail!("This game has no equipment system.") unless g.enabled?
          g
        end

        def carried(ctx, spec, loose: false)
          g = sys(ctx)
          list = loose ? g.loose_items(ctx.actor) : ctx.actor.items
          Targeting.find(list, spec.to_s.strip) or ctx.fail!("You aren't carrying #{spec}.")
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def n(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(2).to_s

        # -- wearing ----------------------------------------------------------------------

        def fmt(ctx) = ctx.engine.presentation.format_for(ctx.session || ctx.actor)

        # Slot by slot, on the formatter. Item names in their
        # rarity's tier colour, with enhancement levels (+3), condition when
        # not pristine, appearance effects and any reason it isn't working.
        # 'detailed' adds quality, rarity and condition columns; 'compact'
        # only names. Empty slots: 'equipment all', or 'display slots all'.
        # Then active sets (with how many bonuses are on), equipment ranks
        # and the load. Slots are the game's own (Gear slot definitions).
        def equipment(ctx)
          g = sys(ctx)
          a = ctx.actor
          f = fmt(ctx)
          worn = g.worn_items(a)
          st = g.state(a)
          show_all = ctx.argv.include?("all") || f.style.option("slots") == "all"
          detailed = f.style.detailed? || ctx.argv.include?("detailed")
          compact = f.style.compact? && !detailed
          rows = []
          keys = g.slot_keys(a)
          filled = 0
          keys.each_key do |k|
            items = worn.select { |_, ks| ks.include?(k) }.keys
            filled += 1 unless items.empty?
            next if items.empty? && !show_all

            label = "#{g.slot_name(k).downcase}>"
            label = "<#{label}"
            if items.empty?
              rows << [f.c(:dim, label), f.c(:dim, "nothing")] + (detailed ? ["", ""] : [])
              next
            end
            items.each_with_index do |i, n|
              row = [n.zero? ? f.c(:label, label) : "", item_label(g, i, st, f, compact: compact)]
              if detailed
                v = g.view(i)
                row << [v.quality&.name, v.rarity && f.tier(v.rarity.name, v.rarity["rank"])].compact.join(" ")
                row << (v.max_durability ? "#{(v.durability_pct).round}%" : "")
              end
              rows << row
            end
          end
          parts = [f.header("Equipment", "#{filled} of #{keys.size} slots")]
          parts << if worn.empty? then "  nothing at all."
                   else f.table(rows, headers: detailed ? ["Slot", "Item", "Quality", "Condition"] : nil, wrap: !detailed, align: %i[l l l r])
                   end
          act = g.active_sets(a)
          unless act.empty?
            sets = act.map do |sid, i|
              s = g.defs.set(sid)
              on = Array(i["thresholds"]).size
              all = (s && s["bonuses"] || {}).size
              "#{f.c(:accent, s&.name || sid)} #{i['count']}/#{i['max']}#{all.positive? ? f.c(:dim, " (#{on} of #{all} bonuses)") : ''}"
            end
            parts += ["", "Sets: #{sets.join(', ')} #{f.hint('(see sets)')}"]
          end
          ranks = g.rank_lines(a) # (1.0.0: equipment ranks)
          parts += ["", *ranks] unless ranks.empty?
          enc = g.encumbrance(a)
          parts += ["", "Carrying #{n(enc['weight'])} of #{n(enc['capacity'])} (#{n(enc['equipped'])} worn): #{enc['state_name']}." +
                    (compact || f.sr? ? "" : "  #{f.bar(enc['weight'], enc['capacity'], size: 10).split.first}")]
          ctx.reply(f.fit(f.lines(*parts)))
        end

        def item_label(g, i, st, f = nil, compact: false)
          v = g.view(i)
          tags = []
          tags << "{red}#{st.inactive[i]}{x}" if st.inactive[i]
          tags << v.condition.name.downcase if v.condition && v.condition.id != "pristine"
          app = g.engine.appearance
          fx = app&.active? ? app.item_tag(i, g.carrier_of(i)) : nil
          tags << fx if fx && !compact
          name = v.name
          extra = ""
          if f
            name = f.tier(name, v.rarity["rank"]) if v.rarity && v.rarity["rank"].to_i.positive?
            lv = v.enhancements.values.sum.to_i
            extra += " #{f.c(:positive, "+#{lv}")}" if lv.positive?
            sock = v.socketed.size
            extra += " #{f.c(:dim, "[#{sock}/#{v.sockets.values.sum}]")}" if !compact && v.sockets.values.sum.positive?
            asc = g.ascension_label(i) # (1.0.0)
            extra += " #{f.c(:accent, asc)}" if asc
          end
          "#{name}#{" (#{tags.join(', ')})" unless tags.empty?}#{extra}"
        end

        def wear(ctx)
          g = sys(ctx)
          ctx.require_args!
          spec, at = ctx.args.split(/\s+(?:on|in|at)\s+/i, 2)
          item = carried(ctx, spec, loose: true)
          keys = guarded(ctx) { g.equip(ctx.actor, item, at: at&.strip) }
          verb = g.view(item).weapon ? "wield" : "wear"
          ctx.reply("You #{verb} #{item.name} (#{keys.map { |k| g.slot_name(k).downcase }.join(', ')}).")
          ctx.room&.broadcast("#{ctx.actor.pn} #{verb}s #{item.name}.", except: ctx.actor) unless g.view(item).conceal
        end

        def remove(ctx)
          g = sys(ctx)
          ctx.require_args!
          worn = g.worn_items(ctx.actor).keys
          items = ctx.args.casecmp?("all") ? worn : [Targeting.find(worn, ctx.args) || ctx.fail!("You aren't using that.")]
          ctx.fail!("You aren't using anything.") if items.empty?
          items.each do |i|
            guarded(ctx) { g.unequip(ctx.actor, i) }
            ctx.reply("You remove #{i.name}.")
          end
        end

        # -- items ------------------------------------------------------------------------

        def inspect_item(ctx)
          ctx.require_args!
          item = ctx.find_target(ctx.args) or ctx.fail!("You don't see that here.")
          # (a person or a vehicle: looked over closely, as Appearance allows)
          if !item.is_a?(Item) && ctx.engine.appearance.active?
            ctx.reply(Views.entity(item, ctx.actor, detail: :examine))
            return General.examined(ctx, item)
          end
          g = sys(ctx)
          ctx.fail!("That is not an item.") unless item.is_a?(Item)
          ctx.reply(describe(g, item, ctx.actor))
          General.examined(ctx, item)
        end

        # An item as a card: at the top its rarity and quality, its
        # name in its tier's colour, its weapon rank, what it is made of and
        # what it is; then only the parts that apply to it: condition and
        # fit, attack profiles side by side, defence, bonuses (equal
        # modifiers added up, each source still named; modifiers with
        # conditions or other operations kept apart), effects, upgrades
        # (enhancements, each gem with what it gives, components,
        # capacity), ranks, its set (pieces you wear) and notes. Nothing is
        # computed here that the gear view doesn't hold.
        def describe(g, item, actor, staff: false, f: nil)
          f ||= g.engine.presentation.format_for(actor.respond_to?(:session) && actor.session ? actor.session : actor)
          v = g.view(item)
          dot = f.style.unicode ? " · " : " - "
          cap = ->(x) { x.to_s.empty? ? x.to_s : x.to_s[0].upcase + x.to_s[1..] }
          tier = v.rarity ? v.rarity["rank"].to_i : 0
          ranks = g.item_ranks(item).filter_map { |tid, r| (t = g.defs.rank(tid)) && [t, r] }

          head = []
          asc_label = g.ascension_label(item) # (1.0.0: its ascension tier)
          grade = [v.rarity && f.tier(v.rarity.name.upcase, tier), asc_label && f.c(:accent, asc_label.upcase),
                   v.quality && f.c(:dim, "#{v.quality.name.upcase} QUALITY")].compact
          head << grade.join(f.c(:dim, dot)) unless grade.empty?
          head << "{bold}#{f.tier(v.name, tier)}{x}#{f.c(:dim, " (x#{v.qty})") if v.qty > 1}"
          ranks.select { |t, _| t["measures"] == "weapon" }.each do |t, r|
            head << "#{cap.(t.name.downcase)}: #{g.rank_label(t, r['rank'])} #{f.c(:dim, "(score #{g.fmt_score(r['score'])})")}"
          end
          mats = v.materials.map { |part, m| "#{"#{part} " unless part.empty?}#{g.defs.material(m)&.name || m}" }
          what = [v.weapon && "#{v.weapon['hands'].to_i >= 2 ? 'two-handed' : 'one-handed'}#{' natural' if v.weapon['natural']}",
                  v.subcategory || (v.category && (g.defs.category(v.category)&.name || v.category))].compact.join(" ")
          kind = [mats.empty? ? nil : mats.join(", "), what.empty? ? nil : cap.(what)].compact
          head << f.c(:dim, kind.join(dot)) unless kind.empty?

          about = []
          if v.max_durability
            frac = v.max_durability.to_f.positive? ? v.durability.to_f / v.max_durability.to_f : 1
            role = !v.functional || frac < 0.33 ? :bad : (frac < 0.66 ? :warn : :good)
            about << ["Condition", f.c(role, "#{v.condition&.name || 'Sound'} #{f.style.unicode ? '—' : '-'} #{n(v.durability)}/#{n(v.max_durability)}#{' (broken)' unless v.functional}")]
          end
          about << ["Weight", "#{n(v.weight)}#{" (#{n(v.total_weight)} in all)" if v.qty > 1}#{dot}volume #{n(v.volume)}"]
          about << ["Worn on", v.slots.map { |alt| alt.map { |s| g.slot_name(s).downcase }.join(' + ') }.join(', or ') + (v.layer == 1 ? "" : " (layer #{v.layer})")] unless v.slots.empty?
          about << ["Covers", v.covers.join(", ")] unless v.covers.empty?
          if (asc = v.ascension)
            used = asc["used"] || {}
            capa = asc["capacity"] || {}
            about << ["Attributes", f.c(used["attributes"].to_i >= capa["attributes"].to_i ? :dim : :accent, "#{used['attributes']}/#{capa['attributes']}")] if capa["attributes"]
            names = v.specializations.map { |sid, r| "#{g.defs.specialization(sid)&.name || sid}#{r > 1 ? " #{roman(r)}" : ''}" }
            about << ["Specialization", names.join(", ")] unless names.empty?
          end
          if v.requires
            ok, = Gear::Conditions.check(g.engine, actor, v.requires)
            about << ["Requires", ok ? Gear::Conditions.describe(v.requires) : f.c(:bad, "#{Gear::Conditions.describe(v.requires)} (not met)")]
          end

          blocks = [[nil, about]]
          if (w = v.weapon) && !w["profiles"].to_h.empty?
            profs = w["profiles"]
            num = ->(x) { x.is_a?(Array) ? x.map { |y| n(y) }.join(f.style.unicode ? "–" : "-") : n(x) }
            rows = [["Damage", ->(pr) { pr["damage"] ? num.(pr["damage"]) : "?" }],
                    ["Type", ->(pr) { Array(pr["types"]).join("/") }]] +
                   %w[interval reach range penetration parry].map { |k| [cap.(k), ->(pr) { pr[k] && num.(pr[k]) }] } +
                   # (1.0.39) the statistics that decide how hard it hits
                   [["Grows with", ->(pr) { g.engine.combat&.enabled? ? g.engine.combat.weapon_stats(pr).map { |k| g.engine.rpg.defs.stat(k)&.name || cap.(k.tr("_", " ")) }.join(", ") : nil }]]
            table = rows.filter_map do |label, get|
              vals = profs.values.map { |pr| get.(pr).to_s }
              [label, *vals] unless vals.all?(&:empty?)
            end
            blocks << ["Attack profiles", [[:table, table, ["", *profs.keys.map { |k| cap.(k) }]]]]
          end
          defence = []
          if (a = v.armor)
            (a["protection"] || {}).each { |p, x| defence << ["#{cap.(p)} protection", n(x)] }
            (a["resist"] || {}).each { |d, x| defence << ["Resists #{d}", "#{(x.to_f * 100).round}%"] }
          end
          if (sh = v.shield)
            sh.except("effects", "notes").each { |k, x| defence << ["Shield #{k}", x.is_a?(Hash) ? x.map { |a2, b2| "#{a2} #{b2}" }.join("/") : x.to_s] }
          end
          blocks << ["Defence", defence]
          blocks << ["Bonuses", combined_mods(v.mods, f, card: true)]
          blocks << ["Effects", v.effects.map { |e| "#{f.c(:positive, e['description'] || e['id'])}#{" (on #{e['on']})" if e['on']}" }]
          blocks.concat(ascension_blocks(g, item, v, f, cap)) if v.ascension

          up = []
          cap_txt = v.capacity.positive? ? f.c(v.used_capacity >= v.capacity ? :dim : :accent, "Capacity #{v.used_capacity}/#{v.capacity}") : ""
          v.enhancements.each_with_index do |(id, l), i|
            up << ["#{g.defs.enhancement(id)&.name || id} #{roman(l)}", i.zero? ? cap_txt : ""]
          end
          up << ["Enhancements", cap_txt] if v.enhancements.empty? && v.capacity.positive?
          gem = f.style.unicode ? "◆" : "*"
          v.socketed.group_by { |x| x["name"] }.each do |name, list|
            share = v.mods.select { |m| m["label"] == name }.group_by { |m| [m["stat"] || m["resource"], m["op"] || "add"] }
            gives = share.map { |(st, op), ms| "#{op == 'add' || op == 'percent' ? f.signed(ms.sum { |m| m['value'].to_f } / list.size, op == 'percent' ? '%' : '') : fmt_mod(ms.first)} #{abbrev(g, st)}" }.join(", ")
            list.each { up << ["#{f.c(:accent, gem)} #{cap.(name.sub(/\A(?:an?|the) /i, ''))}", gives] }
          end
          v.sockets.each do |type, count|
            free = count - v.socketed.count { |x| x["type"] == type }
            free.times { up << [f.c(:dim, "#{f.style.unicode ? '◇' : 'o'} empty #{type} socket"), ""] }
          end
          v.components.each { |part, comp| up << [cap.(part), comp["name"]] }
          blocks << ["Upgrades", up]

          rk = ranks.reject { |t, _| t["measures"] == "weapon" }.map do |t, r|
            wt = t["slot_weights"] && v.slots.first ? g.slot_weight(t, v.slots.first) : 1
            "#{cap.(t.name.downcase)}: scores #{g.fmt_score(r['score'])}#{wt == 1 ? '' : " #{f.c(:dim, "(x#{n(wt)} where it is worn: adds #{g.fmt_score(r['score'] * wt)})")}"}"
          end
          blocks << ["Rank", rk]
          worn = g.state(actor).sets || {} rescue {} # rubocop:disable Style/RescueModifier
          blocks << ["Set", v.sets.flat_map do |sid|
            sd = g.defs.set(sid)
            max = sd && (sd["max"] || sd["pieces"].size)
            have = worn.dig(sid, "count").to_i
            on = Array(worn.dig(sid, "thresholds")).map(&:to_i)
            # each bonus at its piece count, what is active in colour
            rows = (sd ? sd["bonuses"] : {}).map do |c, b|
              desc = Array(b["mods"]).map { |m| "#{fmt_mod(m)} #{(m['stat'] || m['resource']).to_s.tr('_', ' ')}" }
              desc << (b["description"].to_s[/\A[^:]+/] || b["description"]) if b["description"]
              desc += Array(b["effects"]).filter_map { |e| e["name"] } if desc.empty?
              ["#{c} pieces", f.c(on.include?(c.to_i) ? :positive : :dim, desc.join(", "))]
            end
            [["#{f.c(:accent, "#{sd&.name || sid} set")}", max ? f.c(have >= max ? :positive : :dim, "#{have}/#{max} pieces equipped") : ""],
             *rows, f.hint("'sets #{sid}' for every bonus in full")]
          end]

          notes = []
          notes << "Teaches #{g.defs.recipe(v.teaches)&.name || v.teaches}" if v.teaches
          own = Gear::ItemData.bound(item)
          notes << "Bound to #{own['id']} (#{own['mode']})" if own
          { "no_trade" => "Cannot be traded", "no_drop" => "Cannot be dropped", "no_destroy" => "Indestructible" }.each { |k, t| notes << t if v.send(k) }
          notes << "Unique" if v.unique
          if (cr = Gear::ItemData.get(item)["crafted"])
            notes << "Made by #{cr['by']}#{" (#{cr['outcome']})" if cr['outcome']}"
          end
          if staff
            notes << "id #{item.id}, prototype #{item.proto_id}, value #{n(v.value)}"
            Array(Gear::ItemData.get(item)["hist"]).last(8).each { |t, e, d| notes << "#{Time.at(t).utc.strftime('%F %R')} #{e} #{d}" }
          end
          blocks << ["Notes", notes]
          f.card(head, blocks, max: staff ? 100 : 64)
        end

        # An ascended item's card parts: its tiers, capacities and
        # what is dormant; its appearance (what the owner can perceive).
        def ascension_blocks(g, item, v, f, cap)
          asc = v.ascension
          rows = []
          (asc["tracks"] || {}).each_value do |x|
            rows << [x["track_name"], "#{x['tier'].positive? ? f.c(:accent, x['name']) : f.c(:dim, x['name'])} #{f.c(:dim, "(#{x['tier']}/#{x['max']})")}"]
          end
          used = asc["used"] || {}
          (asc["capacity"] || {}).each do |k, n|
            next if k == "attributes"

            rows << [cap.(k), "#{used[k].to_i}/#{n}"]
          end
          (asc["specs"] || {}).each_value { |s| rows << f.c(:warn, "#{s['name']} is dormant (#{s['why']})") unless s["active"] || s["why"].nil? }
          (asc["dormant"] || {}).each { |k, l| rows << f.c(:warn, "Dormant #{k}: #{l.uniq.join(', ')}") unless k == "specialized" || l.empty? }
          looks = []
          app = g.engine.appearance
          if app&.respond_to?(:effects_on?) && app.effects_on?
            looks = YamiMUD.best_effort("ascension: looks") do
              app.known_item_effects(item, g.carrier_of(item) || item).select { |a| a.sources.include?("ascension") }.filter_map do |a|
                t = app.fx_text(a, "detail") || app.fx_text(a, "text")
                t && !t.empty? ? YamiMUD::Appearance::Grammar.cap(t) : nil
              end
            end || []
          end
          [["Ascension", rows], ["Appearance", looks]]
        end

        ROMAN = [[10, "X"], [9, "IX"], [5, "V"], [4, "IV"], [1, "I"]].freeze

        # Enhancement levels as numerals ("Sharpen III"); large ones as digits.
        def roman(l)
          l = l.to_i
          return l.to_s unless l.between?(1, 39)

          ROMAN.each_with_object(+"") { |(v, s), out| (out << s; l -= v) while l >= v } # rubocop:disable Style/Semicolon
        end

        # A statistic's or resource's short name ("STR"), else its name.
        def abbrev(g, id)
          defs = g.engine.rpg&.defs
          d = defs && (defs.stat(id) || defs.resource(id))
          d&.abbrev.to_s.empty? ? id.to_s.tr("_", " ") : d.abbrev
        rescue StandardError
          id.to_s.tr("_", " ")
        end

        # Modifiers added up where that is honest: the same statistic (or
        # resource and target), the same operation and the same condition.
        # Each total names its sources ("Sharpen x3 +5, a ruby x2 +5").
        # Multipliers and overrides, and anything conditional, stay apart.
        def combined_mods(mods, f, card: false)
          groups = mods.group_by { |m| [m["stat"] || "#{m['resource']} #{m['target'] || 'max'}", m["op"] || "add", m["when"]] }
          return card_mods(groups, f) if card

          groups.map do |(what, op, cond), list|
            label = what.to_s.tr("_", " ")
            when_txt = cond ? " #{f.c(:dim, "when #{Gear::Conditions.describe(cond)}")}" : ""
            if %w[add percent].include?(op) || op.nil?
              total = list.sum { |m| m["value"].to_f }
              unit = op == "percent" ? "%" : ""
              srcs = list.group_by { |m| m["label"] || "base" }.map do |src, ms|
                sum = ms.sum { |m| m["value"].to_f }
                "#{src}#{ms.size > 1 ? " x#{ms.size}" : ''} #{sum.negative? ? '' : '+'}#{n(sum)}#{unit}"
              end
              detail = list.size > 1 || list.first["label"] ? "  #{f.c(:dim, srcs.join(', '))}" : ""
              "  #{f.signed(total, unit)} #{label}#{when_txt}#{detail}"
            else
              list.map { |m| "  #{fmt_mod(m)} #{label}#{" (#{m['label']})" if m['label']}#{when_txt}" }.join("\n")
            end
          end
        end

        # The same totals as card rows: "+10 Strength" with its sources at
        # the right ("total of 2: Sharpen x3 +5, a ruby x2 +5" below when
        # there is more than one).
        def card_mods(groups, f)
          groups.flat_map do |(what, op, cond), list|
            label = what.to_s.tr("_", " ").then { |x| x[0].upcase + x[1..] }
            when_txt = cond ? f.c(:dim, "when #{Gear::Conditions.describe(cond)}") : nil
            unless %w[add percent].include?(op)
              next list.map { |m| ["#{f.c(:positive, fmt_mod(m))} #{label}", [m["label"], when_txt].compact.join(" ")] }
            end

            unit = op == "percent" ? "%" : ""
            srcs = list.group_by { |m| m["label"] || "base" }.map do |src, ms|
              sum = ms.sum { |m| m["value"].to_f }
              "#{src}#{ms.size > 1 ? " x#{ms.size}" : ''} #{sum.negative? ? '' : '+'}#{n(sum)}#{unit}"
            end
            left = "#{f.signed(list.sum { |m| m['value'].to_f }, unit)} #{label}"
            if srcs.size > 1
              [[left, [when_txt, f.c(:dim, 'total bonus')].compact.join(' ')], "  #{f.c(:dim, srcs.join(', '))}"]
            else
              src = list.first["label"] && "#{list.first['label']}#{" x#{list.size}" if list.size > 1}"
              [[left, [src && f.c(:dim, src), when_txt].compact.join(" ")]]
            end
          end
        end

        def fmt_mod(m)
          v = m["value"].to_f
          case m["op"]
          when "percent" then "#{v.negative? ? '' : '+'}#{n(v)}%"
          when "mult" then "x#{n(v)}"
          when "override" then "=#{n(v)}"
          else "#{v.negative? ? '' : '+'}#{n(v)}"
          end
        end

        # Differences in properties, modifiers and set bonuses. (1.0.26) What
        # is in use is on the left and the other item on the right, the
        # change marked better or worse; with ranks, requirements (met or
        # not), sets with the pieces worn, and what its props protect from.
        # A second item may follow plainly: compare saber longsword.
        def compare(ctx)
          g = sys(ctx)
          ctx.require_args!
          a_spec, b_spec = ctx.args.split(/\s+(?:with|to|and|vs)\s+/i, 2)
          a = ctx.find_target(a_spec)
          if a.nil? && b_spec.nil? && ctx.argv.size > 1
            (1...ctx.argv.size).each do |n|
              x = ctx.find_target(ctx.argv.first(n).join(" ")) or next
              y = ctx.find_target(ctx.argv.drop(n).join(" ")) or next
              a = x
              b_spec = ctx.argv.drop(n).join(" ")
              break if y
            end
          end
          a or ctx.fail!("You don't see #{a_spec}.")
          ctx.fail!("That is not an item.") unless a.is_a?(Item)
          va = g.view(a)
          if b_spec
            b = ctx.find_target(b_spec) or ctx.fail!("You don't see #{b_spec}.")
            ctx.fail!("That is not an item.") unless b.is_a?(Item)
          else
            slots = va.slots.flatten
            worn = g.worn_items(ctx.actor).select { |i, ks| !i.equal?(a) && ks.any? { |k| slots.include?(k.split(".").first) } }.keys
            # (a weapon against the weapon in hand, not the shield beside it)
            b = a
            a = worn.find { |i| !g.view(i).weapon == !va.weapon } || worn.first ||
                ctx.fail!("You wear nothing in its place; compare it with another item.")
          end
          va = g.view(a)
          vb = g.view(b)
          rows = comparison(ctx, g, a, va, b, vb)
          f = fmt(ctx)
          cols = b_spec ? [a.name, b.name] : ["Now: #{a.name}", b.name]
          note = "Rank and price say little by themselves: what matters is what you use. 'inspect <item>' has the rest."
          ctx.reply(f.lines("{bwhite}Comparison{x}", f.table(rows, headers: ["", *cols]), f.hint(note)))
        end

        # [[label, one, other (change)], ...]
        def comparison(ctx, g, a, va, b, vb)
          f = fmt(ctx)
          rows = []
          num = lambda do |label, x, y, better = :more|
            next if x.nil? && y.nil?

            d = (y.to_f - x.to_f).round(4)
            change = ""
            unless d.zero?
              good = better == :more ? d.positive? : d.negative?
              t = "#{d.positive? ? '+' : '-'}#{n(d.abs)}"
              change = if better == :neither then " (#{t})"
                       elsif f.sr? then " (#{t}, #{good ? 'better' : 'worse'})"
                       else " (#{f.c(good ? :positive : :negative, t)})"
                       end
            end
            rows << [label, n(x || 0), "#{n(y || 0)}#{change}"]
          end
          same = ->(label, x, y) { rows << [label, x.to_s, y.to_s] unless x.to_s.empty? && y.to_s.empty? }
          (Array(va.weapon&.[]("profiles")&.keys) | Array(vb.weapon&.[]("profiles")&.keys)).each do |p|
            da = va.weapon&.dig("profiles", p, "damage")
            db = vb.weapon&.dig("profiles", p, "damage")
            num.("#{p} damage (avg)", da && (da.sum / 2.0), db && (db.sum / 2.0))
          end
          parts = ((va.armor&.[]("protection") || {}).keys | (vb.armor&.[]("protection") || {}).keys)
          parts.each { |p| num.("protection #{p.tr('_', ' ')}", va.armor&.dig("protection", p), vb.armor&.dig("protection", p)) }
          res = ((va.armor&.[]("resist") || {}).keys | (vb.armor&.[]("resist") || {}).keys)
          res.each { |r| num.("resists #{r.tr('_', ' ')} (%)", va.armor&.dig("resist", r).to_f * 100, vb.armor&.dig("resist", r).to_f * 100) }
          %w[block absorb coverage].each { |k| num.("shield #{k}", va.shield&.[](k), vb.shield&.[](k)) } if va.shield || vb.shield
          totals = ->(v) { v.mods.each_with_object(Hash.new(0.0)) { |m, h| h["#{fmt_op(m)} #{(m['stat'] || "#{m['resource']} #{m['target'] || 'max'}").tr('_', ' ')}"] += m["value"].to_f } }
          ta = totals.(va)
          tb = totals.(vb)
          (ta.keys | tb.keys).each { |k| num.(k, ta[k], tb[k]) }
          # numbers a game keeps under its items' props (survival: {heat: 30})
          pa = va.props || {}
          pb = vb.props || {}
          (pa.keys | pb.keys).each do |k|
            ha = pa[k].is_a?(Hash) ? pa[k] : {}
            hb = pb[k].is_a?(Hash) ? pb[k] : {}
            (ha.keys | hb.keys).each { |x| num.("#{k.tr('_', ' ')}: #{x.tr('_', ' ')}", ha[x], hb[x]) if [ha[x], hb[x]].compact.all?(Numeric) }
          end
          num.("weight", va.weight, vb.weight, :less)
          num.("durability", va.max_durability, vb.max_durability)
          same.("condition", va.max_durability.to_f.positive? ? "#{va.durability_pct.round}%" : "", vb.max_durability.to_f.positive? ? "#{vb.durability_pct.round}%" : "")
          same.("quality", va.quality&.name, vb.quality&.name)
          same.("rarity", va.rarity&.name, vb.rarity&.name)
          rank = ->(i) { g.item_ranks(i).filter_map { |tid, h| (t = g.defs.get(:rank, tid)) && h["rank"] ? g.rank_name(t, h["rank"]) : nil }.first }
          same.("rank", rank.(a), rank.(b))
          if va.ascension || vb.ascension # (1.0.0)
            same.("ascension", g.ascension_label(a), g.ascension_label(b))
            sp = ->(v) { v.specializations.keys.map { |s| g.defs.specialization(s)&.name || s }.join(", ") }
            same.("specialization", sp.(va), sp.(vb))
            num.("attribute capacity", va.ascension&.dig("capacity", "attributes"), vb.ascension&.dig("capacity", "attributes")) if va.ascension&.dig("capacity", "attributes") || vb.ascension&.dig("capacity", "attributes")
          end
          worn = g.worn_items(ctx.actor).keys
          sets = lambda do |i, v|
            v.sets.filter_map do |s|
              d = g.defs.set(s) or next
              have = worn.count { |w| g.view(w).sets.include?(s) } + (worn.include?(i) ? 0 : 1)
              "#{d.name} (#{have} of #{d['max'] || d['pieces'].size})"
            end.join(", ")
          end
          same.("set", sets.(a, va), sets.(b, vb))
          need = lambda do |v|
            next "" if v.requires.nil? || v.requires.empty?

            ok, why = Gear::Conditions.check(ctx.engine, ctx.actor, v.requires)
            ok ? "met" : f.c(:warning, "needs #{why}")
          end
          same.("requirements", need.(va), need.(vb))
          num.("value", va.value, vb.value, :neither)
          rows
        end

        def fmt_op(m) = { "percent" => "%", "mult" => "x", "override" => "=" }[m["op"]] || "+"

        # Each set: completion (a bar), pieces worn and missing, every
        # bonus marked on or off, abilities unlocked, and the next bonus.
        def sets(ctx)
          g = sys(ctx)
          f = fmt(ctx)
          info = g.state(ctx.actor).sets || {}
          wanted = ctx.args.to_s.strip
          list = wanted.empty? ? info.keys : [g.defs.find(:set, wanted)&.id || ctx.fail!("There is no equipment set called '#{wanted}'.")]
          ctx.fail!("You wear no pieces of any set.") if list.empty?
          parts = []
          list.each do |sid|
            s = g.defs.set(sid)
            i = info[sid] || { "count" => 0, "pieces" => {}, "thresholds" => [], "active" => false }
            max = s["max"] || s["pieces"].size
            parts << "{bwhite}#{s.name}{x}: #{i['count']} of #{max} pieces#{" {red}(#{i['why']}){x}" if i['why'] && i['count'].positive? && !i['active']}" \
                     "#{f.sr? ? '' : "  #{f.progress(i['count'], max, size: max.clamp(4, 12), role: :accent).split.first}"}"
            s["pieces"].each do |p|
              have = i["pieces"][p["key"]]
              names = p["protos"].map { |r| g.world.prototype(r)&.name || r }
              mark = have ? f.status(true) : f.c(:dim, f.sr? ? "missing" : "·")
              parts << "  #{mark} #{have ? '' : '{dim}'}#{p['name'] || names.join(' or ')}#{" (#{g.slot_name(p['slot']).downcase})" if p['slot']}#{have ? '' : '{x}'}"
            end
            s["bonuses"].each do |c, b|
              on = i["thresholds"].include?(c.to_i)
              desc = Array(b["mods"]).map { |m| "#{fmt_mod(m)} #{(m['stat'] || m['resource']).tr('_', ' ')}" } +
                     Array(b["unlocks"]).map { |u| "unlocks #{f.c(on ? :positive : :dim, u.tr('_', ' '))}" }
              desc << b["description"] if b["description"]
              parts << "  #{on ? '{green}' : '{dim}'}#{c} pieces: #{desc.join(', ')}{x}#{on ? '' : f.c(:dim, ' (inactive)')}"
            end
            parts << "  #{f.c(:dim, s['description'])}" if s["description"] && !s["description"].to_s.empty? # (1.0.12)
            if (sa = s["ascension"]) # bonuses for ascended pieces
              ai = i["ascension"] || { "thresholds" => [], "pieces" => 0, "points" => 0 }
              parts << "  {bwhite}Ascended{x}: #{ai['pieces']} pieces, #{ai['points']} tiers in all"
              sa["thresholds"].each do |th|
                on = ai["thresholds"].include?(th["key"])
                need = [th["pieces"] && "#{th['pieces']} ascended", th["min_tier"] && "#{g.ascension_tier_name(th['min_tier'])}+",
                        th["points"] && "#{th['points']} tiers", th["specialization"] && (g.defs.specialization(th["specialization"])&.name || th["specialization"]),
                        th["complete"] && "the whole set"].compact.join(", ")
                desc = [th["name"], Array(th["mods"]).map { |m| "#{fmt_mod(m)} #{(m['stat'] || m['resource']).tr('_', ' ')}" }.join(", "),
                        Array(th["unlocks"]).map { |u| "unlocks #{u.tr('_', ' ')}" }.join(", "),
                        Array(th["effects"]).filter_map { |e| e["description"] }.join(" ")].reject { |x| x.to_s.empty? }.join(": ") # (1.0.12: effects described)
                parts << "  #{on ? '{green}' : '{dim}'}#{need}: #{desc}{x}#{on ? '' : f.c(:dim, ' (inactive)')}"
              end
            end
            parts << "  next bonus at #{i['next']} pieces" if i["next"]
            parts << "  #{s['mode'] == 'replace' ? 'Only the highest bonus applies.' : 'Bonuses add up.'}"
          end
          ctx.reply(f.fit(parts.join("\n")))
        end

        def split(ctx)
          g = sys(ctx)
          m = ctx.args.match(/\A(.+?)\s+(\d+)\z/) or ctx.usage!
          item = carried(ctx, m[1], loose: true)
          part = guarded(ctx) { g.split_stack(item, m[2].to_i) }
          ctx.reply("You split off #{Gear::ItemData.qty(part)} of #{item.name}.")
        end

        # -- crafting ---------------------------------------------------------------------

        def craft(ctx)
          g = sys(ctx)
          ctx.require_args!
          if ctx.arg(0).casecmp?("cancel")
            jobs = Array(ctx.actor.craft_data["jobs"])
            ctx.fail!("You aren't making anything.") if jobs.empty?
            job = ctx.arg(1) ? jobs.find { |j| j["id"] == ctx.arg(1) || j["recipe"].start_with?(ctx.arg(1).downcase) } : jobs.last
            ctx.fail!("No such job.") unless job
            guarded(ctx) { g.cancel_job(ctx.actor, job["id"]) }
            return
          end
          words = ctx.argv.dup
          count = 1
          count = words.pop[1..].to_i if words.last&.match?(/\Ax\d+\z/i)
          name = words.join(" ")
          r = g.defs.find(:recipe, name) or ctx.fail!("You know no recipe called #{name}.")
          shop = ctx.engine.gameplay&.commerce&.shop_in(ctx.room)&.first
          fee = shop && Array(shop["crafts"]).include?(r.id) ? shop["craft_fee"].to_i : 0
          cur = nil
          if fee.positive?
            cur = shop["currency"] || ctx.engine.gameplay.default_currency
            ctx.fail!("Using the workshop costs #{ctx.engine.economy.fmt(cur, fee)}.") if ctx.actor.balance(cur) < fee
          end
          eco = ctx.engine.economy
          begin
            job = eco.atomic do
              eco.charge(ctx.actor, cur, fee, to: eco.merchant_account(shop), sink: "workshop", meta: { "recipe" => r.id }) if fee.positive?
              g.craft(ctx.actor, r.id, count: count)
            end
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          ctx.room&.broadcast("#{ctx.actor.pn} sets to work on #{r.name.downcase}.", except: ctx.actor) if job && job["ends"]
        end

        def recipes(ctx)
          g = sys(ctx)
          if ctx.arg(0)&.casecmp?("learn") || ctx.arg(0)&.casecmp?("study")
            item = carried(ctx, ctx.argv.drop(1).join(" "), loose: true)
            r = guarded(ctx) { g.study(ctx.actor, item) }
            return ctx.reply("You learn how to make #{r.name}.")
          end
          if (word = ctx.args.to_s.strip) != ""
            r = g.defs.find(:recipe, word) or ctx.fail!("There is no recipe #{word}.")
            return ctx.reply(recipe_detail(g, ctx.actor, r))
          end
          list = g.known_recipes(ctx.actor).reject { |r| r["repair"] }
          ctx.fail!("You know no recipes.") if list.empty?
          lines = [Views.heading(ctx.actor, "Recipes", "#{list.size} known")]
          list.group_by { |r| r["discipline"] }.each do |d, rs|
            lines << "#{g.defs.discipline(d)&.name || d || 'General'}:"
            rs.each do |r|
              ok = g.plan(ctx.actor, r).problems.empty?
              lines << "  #{ok ? '{green}*{x}' : ' '} #{r.name}#{" (#{r['duration'].to_i}s)" if r['duration'].to_f.positive?}"
            end
          end
          lines << "{green}*{x} you can make it here and now. recipes <name> for details."
          ctx.reply(lines.join("\n"))
        end

        def recipe_detail(g, actor, r)
          pl = g.plan(actor, r)
          lines = ["{bwhite}#{r.name}{x}#{" (#{g.defs.discipline(r['discipline'])&.name})" if r['discipline']}"]
          lines << "  #{r['description']}" if r["description"]
          lines << "  needs: #{Array(r['inputs']).map { |i| g.input_label(i) }.join(', ')}" unless Array(r["inputs"]).empty?
          lines << "  tools: #{Array(r['tools']).join(', ')}" unless Array(r["tools"]).empty?
          lines << "  at: #{g.defs.station(r['station'])&.name || r['station']}" if r["station"]
          lines << "  costs: #{r['costs'].map { |k, v| "#{n(v)} #{k}" }.join(', ')}" if r["costs"]
          lines << "  price: #{r['money'].map { |k, v| "#{v} #{k}" }.join(', ')}" if r["money"]
          lines << "  requires: #{Gear::Conditions.describe(r['requires'])}" if r["requires"]
          lines << "  time: #{r['duration'].to_i}s" if r["duration"].to_f.positive?
          lines << "  makes: #{Array(r['outputs']).map { |o| "#{o['qty'] || 1} x #{g.world.prototype(o['item'])&.name || o['item']}" }.join(', ')}"
          lines << (pl.problems.empty? ? "  {green}You can make it now.{x}" : "  {yellow}#{pl.problems.first}{x}")
          lines.join("\n")
        end

        def crafting(ctx)
          g = sys(ctx)
          jobs = g.jobs_of(ctx.actor)
          ctx.fail!("You aren't making anything.") if jobs.empty?
          lines = ["{bwhite}You are making:{x}"]
          jobs.each do |j|
            bar = "[#{'#' * (j['progress'] / 10)}#{'-' * (10 - j['progress'] / 10)}]"
            lines << "  #{j['name']} #{bar} #{j['paused'] ? "paused (#{j['reason']})" : "#{j['remaining'].round}s left"}  #{j['id']}"
          end
          ctx.reply(lines.join("\n"))
        end

        def salvage(ctx)
          g = sys(ctx)
          ctx.require_args!
          item = carried(ctx, ctx.args, loose: true)
          name = item.name
          made = guarded(ctx) { g.salvage(ctx.actor, item) }
          got = made.group_by(&:name).map { |nm, l| "#{nm}#{" (x#{l.sum { |i| Gear::ItemData.qty(i) }})" if l.sum { |i| Gear::ItemData.qty(i) } > 1}" }
          ctx.reply(got.empty? ? "You take #{name} apart, but nothing useful is left." : "You take #{name} apart: #{got.join(', ')}.")
        end

        def enhance(ctx)
          g = sys(ctx)
          ctx.require_args!(2)
          return if AdvancementCommands.enhance_sub(ctx)

          if ctx.arg(1).casecmp?("remove")
            item = carried(ctx, ctx.arg(0))
            lvl = guarded(ctx) { g.revert_enhancement(ctx.actor, item, ctx.argv.drop(2).join("_")) }
            return ctx.reply("You undo some of the work on #{item.name} (now level #{lvl}).")
          end
          AdvancementCommands.advance(ctx)
        end

        def socket(ctx)
          g = sys(ctx)
          m = ctx.args.match(/\A(.+?)\s+(?:in|into|on|to)\s+(.+)\z/i) or ctx.usage!
          att = carried(ctx, m[1], loose: true)
          host = carried(ctx, m[2])
          guarded(ctx) { g.attach(ctx.actor, host, att) }
          ctx.reply("You set #{att.name} into #{host.name}.")
        end

        def detach(ctx)
          g = sys(ctx)
          m = ctx.args.match(/\A(.+?)\s+(?:from|out of|off)\s+(.+)\z/i) or ctx.usage!
          host = carried(ctx, m[2])
          back = guarded(ctx) { g.detach(ctx.actor, host, m[1]) }
          ctx.reply(back ? "You take #{back.name} out of #{host.name}." : "It crumbles as you take it out of #{host.name}.")
        end

        def appraise(ctx)
          g = sys(ctx)
          ctx.require_args!
          item = ctx.find_target(ctx.args) or ctx.fail!("You don't see that here.")
          ctx.fail!("That is not an item.") unless item.is_a?(Item)
          a = g.appraise(item)
          shop = ctx.engine.gameplay&.commerce&.shop_in(ctx.room)&.first
          cur = shop&.[]("currency") || ctx.engine.gameplay&.default_currency || "coins"
          if shop&.[]("appraises")
            ctx.reply("#{item.name} is worth #{n(a['total'])} #{cur}#{" (#{n(a['unit'])} each)" if a['qty'] > 1}.")
          else
            lo = (a["total"] * 0.8).floor
            hi = (a["total"] * 1.2).ceil
            ctx.reply("You guess #{item.name} is worth #{lo}-#{hi} #{cur}#{" (#{a['condition'].downcase})" if a['condition']}.")
          end
        end

        # -- staff ------------------------------------------------------------------------

        def staff(ctx)
          g = sys(ctx)
          ctx.require_args!
          who = ctx.arg(0)
          by = "#{ctx.account&.name || 'system'} (#{ctx.role})"
          return unique_staff(ctx, g, by) if who.casecmp?("unique")

          target = ctx.find_target(who) || ctx.world.character(who.capitalize) || ctx.world.find(who)
          return offline_staff(ctx, g, who, by) if target.nil? && ctx.engine.players.exists?(who.to_s.downcase)
          ctx.fail!("Nothing called #{who} here.") unless target
          if target.is_a?(Item)
            return ctx.reply(describe(g, target, ctx.actor, staff: true))
          end
          ctx.fail!("That is not a character or an NPC.") unless target.is_a?(Actor)
          if target.is_a?(Character)
            ctx.fail!("Only admins may change players' equipment.") unless ctx.can?("admin")
          else
            StaffAccess.entity!(ctx, target, target.name) # (a player's companion or mount too: admins)
          end
          verb = ctx.arg(1)&.downcase
          find_item = ->(spec) { Targeting.find(target.items, spec.to_s) || ctx.fail!("#{target.name} has no #{spec}.") }
          out = guarded(ctx) do
            case verb
            when nil then overview(g, target)
            when "give"
              proto = ctx.arg(2) or ctx.usage!
              qty = (ctx.arg(3) || 1).to_i.clamp(1, 1000)
              ctx.fail!("No item prototype #{proto}.") unless ctx.world.prototype(proto)&.kind == "item"
              stack = ctx.world.prototype(proto)["gear"].is_a?(Hash) && ctx.world.prototype(proto)["gear"]["stackable"]
              made = (stack ? 1 : qty).times.map { ctx.world.spawn(proto, into: target, spawned_by: "staff:#{ctx.account&.name}") }
              Gear::ItemData.change(made.first) { |gg| gg["n"] = qty } if stack && qty > 1
              made.each { |i| Gear::ItemData.note(i, "created", by) && g.item_changed(i) }
              Log.audit("GEAR give #{proto} x#{qty} to #{target.name} by #{by}")
              "Gave #{target.name} #{qty} x #{made.first.name}."
            when "unequip"
              i = find_item.(ctx.argv.drop(2).join(" "))
              g.unequip(target, i, by: by)
              "Took #{i.name} off #{target.name}."
            when "durability"
              i = find_item.(ctx.arg(2))
              v = g.view(i)
              ctx.fail!("#{i.name} has no durability.") unless v.max_durability
              val = Gear.number(ctx.arg(3), "durability").clamp(0, v.max_durability)
              g.change_item(i, history: ["durability set", "#{val} by #{by}"]) { |gg| gg["dur"] = val }
              Log.audit("GEAR durability #{i.id}=#{val} by #{by}")
              "#{i.name}: #{n(val)}/#{n(v.max_durability)}."
            when "repair"
              i = find_item.(ctx.argv.drop(2).join(" "))
              g.change_item(i, history: ["repaired", "by #{by}"]) { |gg| gg.delete("dur") }
              Log.audit("GEAR repair #{i.id} by #{by}")
              "Repaired #{i.name}."
            when "bind"
              i = find_item.(ctx.arg(2))
              g.rebind(i, mode: ctx.arg(3), to: ctx.arg(4), by: by)
              "#{i.name} is bound to #{ctx.arg(4)} (#{ctx.arg(3)})."
            when "unbind"
              i = find_item.(ctx.argv.drop(2).join(" "))
              g.rebind(i, by: by)
              "#{i.name} is no longer bound."
            when "learn"
              g.learn(target, ctx.arg(2), by: by) ? "#{target.name} learns #{ctx.arg(2)}." : "#{target.name} already knows it."
            when "forget"
              g.forget(target, ctx.arg(2))
              "#{target.name} forgets #{ctx.arg(2)}."
            when "cancel"
              g.cancel_job(target, ctx.arg(2), reason: "cancelled by staff", by: by)
              "Cancelled."
            when "loot"
              made = g.generate_loot(ctx.arg(2), into: target, seed: ctx.arg(3)&.to_i, source: "staff:#{ctx.account&.name}")
              Log.audit("GEAR loot #{ctx.arg(2)} into #{target.name} by #{by}")
              "Generated: #{made.map(&:name).join(', ').then { |s| s.empty? ? 'nothing' : s }}."
            else ctx.usage!
            end
          end
          ctx.reply(out)
        end

        # gear unique [proto [release]]: the world-unique item registry.
        def unique_staff(ctx, g, by)
          ctx.fail!("Only admins may manage unique items.") unless ctx.can?("admin")
          proto = ctx.arg(1)
          if proto.nil?
            list = g.uniques
            return ctx.reply("No world-unique items exist.") if list.empty?

            return ctx.reply(list.sort.map { |p, ids| "  #{p}: #{ids.join(', ')}" }.unshift("World-unique items:").join("\n"))
          end
          ctx.fail!("#{proto} is not a world-unique item.") unless g.unique_world?(proto)
          ids = g.unique_holders(proto)
          case ctx.arg(2)&.downcase
          when nil
            ctx.reply(ids.empty? ? "#{proto}: none exists; it may be made." : "#{proto}: #{ids.join(', ')}")
          when "release"
            g.release_all_uniques(proto)
            Log.audit("GEAR unique release #{proto} (#{ids.join(', ')}) by #{by}")
            ctx.reply("#{proto} may be made again (released #{ids.size} claim#{'s' unless ids.size == 1}).")
          else ctx.usage!
          end
        end

        # Players who are not in the game (admins): their save file, locked
        # against logins while it changes, written only if unchanged
        # meanwhile (engine.offline). Equipment bonuses are derived again at
        # login, so changes here are to the items and recipes themselves.
        OFFLINE_VERBS = %w[give take unequip durability repair bind unbind learn forget].freeze

        def offline_staff(ctx, g, who, by)
          ctx.fail!("Only admins may inspect or change players who are not in the game.") unless ctx.can?("admin")
          off = ctx.engine.offline
          verb = ctx.arg(1)&.downcase
          if verb.nil?
            char = guarded(ctx) { off.inspect_character(who) }
            return ctx.reply("{yellow}(offline){x} #{offline_overview(g, char)}")
          end
          ctx.fail!("Offline: #{OFFLINE_VERBS.join(', ')} (jobs carry on at login; cancel them then).") unless OFFLINE_VERBS.include?(verb)
          session = ctx.session
          text = nil
          guarded(ctx) do
            off.edit(who, by: by, on_done: lambda do |err, _|
              session&.send_line(err ? "{red}Not saved: #{err.message}{x}" : "{yellow}(offline, saved){x} #{text}")
            end) { |char, _| text = offline_change(ctx, g, char, verb, by) }
          end
        end

        def offline_change(ctx, g, char, verb, by)
          all = ->(e) { e.contents.flat_map { |c| [c] + (c.respond_to?(:contents) ? all.(c) : []) } }
          find = lambda do |spec|
            items = all.(char).grep(Item)
            items.find { |i| i.id == spec } || Targeting.find(items, spec.to_s) || raise(ValidationError, "#{char.name} has no #{spec}.")
          end
          rest = ctx.argv.drop(2).join(" ")
          case verb
          when "give"
            proto = ctx.world.prototype(ctx.arg(2).to_s)
            raise ValidationError, "No item prototype #{ctx.arg(2)}." unless proto&.kind == "item"

            qty = (ctx.arg(3) || 1).to_i.clamp(1, 1000)
            stack = proto["gear"].is_a?(Hash) && proto["gear"]["stackable"]
            ctx.world.spawn_allowed!(proto.id, stack ? 1 : qty)
            made = (stack ? 1 : qty).times.map do
              i = proto.instantiate(spawned_by: "staff:#{ctx.account&.name}")
              i.move_to(char)
              Gear::ItemData.note(i, "created", by)
              i
            end
            Gear::ItemData.change(made.first) { |gg| gg["n"] = qty } if stack && qty > 1
            made.each { |i| g.claim_unique(i) }
            Log.audit("GEAR give #{proto.id} x#{qty} to #{char.name} (offline) by #{by}")
            "Gave #{char.name} #{qty} x #{made.first.name}."
          when "take"
            i = find.(rest)
            raise ValidationError, "#{i.name} is being used for crafting; it is freed when the job ends." if Gear::ItemData.reserved(i)

            i.move_to(nil)
            g.each_unique_in(i) { |p, id| g.release_unique(p, id) }
            Log.audit("GEAR take #{i.id} from #{char.name} (offline) by #{by}")
            "Took #{i.name} from #{char.name}."
          when "unequip"
            i = find.(rest)
            raise ValidationError, "#{char.name} isn't wearing #{i.name}." unless Gear::ItemData.worn?(i)

            Gear::ItemData.change(i, history: ["removed", "by #{by}"]) { |gg| gg.delete("worn") }
            "Took #{i.name} off #{char.name}."
          when "durability"
            i = find.(ctx.arg(2))
            v = g.view(i)
            raise ValidationError, "#{i.name} has no durability." unless v.max_durability

            val = Gear.number(ctx.arg(3), "durability").clamp(0, v.max_durability)
            Gear::ItemData.change(i, history: ["durability set", "#{val} by #{by}"]) { |gg| gg["dur"] = val }
            "#{i.name}: #{n(val)}/#{n(v.max_durability)}."
          when "repair"
            i = find.(rest)
            Gear::ItemData.change(i, history: ["repaired", "by #{by}"]) { |gg| gg.delete("dur") }
            "Repaired #{i.name}."
          when "bind", "unbind"
            i = find.(verb == "bind" ? ctx.arg(2) : rest)
            mode = verb == "bind" ? (ctx.arg(3) or ctx.usage!) : nil
            Gear::ItemData.change(i, history: ["rebound", "#{mode}:#{ctx.arg(4)} by #{by}"]) do |gg|
              mode ? gg["own"] = { "mode" => mode, "id" => ctx.arg(4).to_s } : gg.delete("own")
            end
            mode ? "#{i.name} is bound to #{ctx.arg(4)} (#{mode})." : "#{i.name} is no longer bound."
          when "learn", "forget"
            r = g.defs.recipe(ctx.arg(2).to_s) or raise ValidationError, "There is no recipe #{ctx.arg(2)}."
            known = (char.craft_data["known"] ||= [])
            verb == "learn" ? (known << r.id unless known.include?(r.id)) : known.delete(r.id)
            char.craft_data.delete("known") if known.empty?
            "#{char.name} #{verb == 'learn' ? 'learns' : 'forgets'} #{r.id}."
          end
        end

        def offline_overview(g, char)
          lines = ["{bwhite}#{char.name}{x}"]
          char.items.each do |i|
            q = Gear::ItemData.qty(i)
            v = g.view(i)
            worn = Gear::ItemData.worn(i)
            bits = []
            bits << "worn: #{worn.map { |k| g.slot_name(k).downcase }.join('+')}" if worn
            bits << "#{n(v.durability)}/#{n(v.max_durability)}" if v.max_durability
            bits << "bound" if Gear::ItemData.bound(i)
            bits << "reserved" if Gear::ItemData.reserved(i)
            lines << "  #{i.name}#{" x#{q}" if q > 1} [#{i.id}]#{" (#{bits.join(', ')})" unless bits.empty?}"
          end
          Array(char.craft_data["jobs"]).each { |j| lines << "  crafting #{j['name'] || j['recipe']} #{j['id']}#{' (paused)' if j['paused']}" }
          lines << "  recipes known: #{Array(char.craft_data['known']).join(', ')}" if char.craft_data["known"]
          lines.join("\n")
        end

        def overview(g, a)
          st = g.state(a)
          g.refresh(a) if st.worn.nil? && st.active.empty?
          lines = ["{bwhite}#{a.name}{x}"]
          g.worn_items(a).each do |i, ks|
            lines << "  #{ks.map { |k| g.slot_name(k).downcase }.join('+')}: #{item_label(g, i, st)} [#{i.id}]"
          end
          loose = g.loose_items(a)
          lines << "  carrying: #{loose.map { |i| "#{i.name}#{" x#{Gear::ItemData.qty(i)}" if Gear::ItemData.qty(i) > 1} [#{i.id}]" }.join(', ')}" unless loose.empty?
          enc = g.encumbrance(a)
          lines << "  weight #{n(enc['weight'])}/#{n(enc['capacity'])} (#{enc['state_name']})"
          g.active_sets(a).each { |sid, i| lines << "  set #{sid}: #{i['count']} pieces, bonuses #{i['thresholds'].join(', ')}" }
          g.jobs_of(a).each { |j| lines << "  crafting #{j['name']} #{j['progress']}% #{j['id']}" }
          lines << "  recipes known: #{Array(a.craft_data['known']).join(', ')}" if a.craft_data["known"]
          lines.join("\n")
        end
      end
    end
  end
end
