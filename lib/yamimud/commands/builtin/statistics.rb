# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Statistics (Universal RPG Library).
      #
      #   stats [statistic | compact | table]     a player's own statistics
      #   rpgstat <who> [statistic]               builders/admins: anyone's, with the calculation
      #   rpgstat <who> base|progress|mod|unmod|reset|omit|restore ...   changes (audited)
      # ("stat" stays the builders' raw-data command.)
      module Statistics
        module_function

        # name/aliases: rpg.command and rpg.aliases (a game may call it "score").
        def register(r, name: "stats", aliases: %w[statistics])
          r.register(name, aliases: aliases, priority: 20, category: "character", usage: "#{name} [statistic | compact | table]",
                           help: "Show your statistics: natural and effective values, ranks, progression and " \
                                 "modifiers. 'stats compact' or 'stats table' sets how they are shown.") do |ctx|
            own(ctx)
          end
          r.register("rpgstat", aliases: %w[rstat], capability: "build", category: "building",
                                usage: "rpgstat <who> [statistic] | rpgstat <who> base|progress|mod|unmod|reset|omit|restore ... | rpgstat defs",
                             help: <<~HELP.strip) do |ctx|
                               Inspect or change statistics of an NPC here (builders: in areas you build) or a player (admins).
                                 rpgstat <who>                          all statistics
                                 rpgstat <who> <statistic>              how its effective value is calculated
                                 rpgstat <who> base <statistic> <n>     set the base value
                                 rpgstat <who> progress <statistic> <n> add permanent progression (may be negative)
                                 rpgstat <who> mod <statistic> <add|percent|mult|override> <n> [seconds] [permanent|persistent|session|transient] [id]
                                 rpgstat <who> unmod <modifier id>
                                 rpgstat <who> reset [progression|modifiers|base|all] [statistic]
                                 rpgstat <who> omit|restore <statistic> this entity lacks / has a statistic
                                 rpgstat defs                           the definitions in force
                             HELP
            staff(ctx)
          end
        end

        def lib(ctx)
          l = ctx.engine.rpg
          ctx.fail!("This game has no statistics.") unless l.enabled?
          l
        end

        def own(ctx)
          l = lib(ctx)
          char = ctx.actor
          ctx.fail!("Only characters have statistics.") unless char.is_a?(Character)
          word = ctx.arg(0)&.downcase
          if %w[compact table].include?(word)
            char.set_setting("stats_format", word)
            return ctx.reply("Statistics will be shown as a #{word == 'compact' ? 'compact line' : 'table'}.")
          end
          l.ensure_stats(char)
          if word
            stat = l.defs.find(word) or ctx.fail!("There is no statistic called #{word}.")
            return ctx.reply(detail(l, char, stat.id, staff: false))
          end
          format = char.setting("stats_format") || l.config("format", "table")
          ctx.reply(format == "compact" ? compact(l, char) : table(l, char, char.name, f: ctx.engine.presentation.format_for(ctx.session || char)))
        end

        # Live entities, and (admins) characters who are not in the game:
        # their save file is read, or changed under a lock (RPG::Offline).
        def staff(ctx)
          l = lib(ctx)
          ctx.require_args!
          return ctx.reply(definitions(l)) if ctx.arg(0).casecmp?("defs")

          verb = ctx.arg(1)&.downcase
          by = "#{ctx.account&.name || 'system'} (#{ctx.role})"
          Builtin::Statistics.on_target(ctx, ctx.arg(0), change: !(verb.nil? || l.defs.find(verb))) do |target|
            staff_op(ctx, l, target, verb, by)
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        # Runs the block on a live target here, or on a saved character
        # (admins). Changes to a saved character are written atomically; the
        # reply comes when the write finished.
        def on_target(ctx, word, change:, what: "statistics", &blk)
          target = find(ctx, word, offline: true)
          if target
            authorize!(ctx, target, what)
            return ctx.reply(blk.call(target))
          end
          ctx.fail!("Only admins may inspect or change players who are not in the game.") unless ctx.can?("admin")

          off = ctx.engine.offline
          unless change
            char = off.inspect_character(word)
            return ctx.reply("{yellow}(offline){x} #{blk.call(char)}")
          end
          session = ctx.session
          by = "#{ctx.account&.name || 'system'} (#{ctx.role})"
          text = nil
          off.edit(word, by: by, on_done: lambda do |err, _|
            session&.send_line(err ? "{red}Not saved: #{err.message}{x}" : "{yellow}(offline, saved){x} #{text}")
          end) { |char, _| text = blk.call(char) }
        end

        def staff_op(ctx, l, target, verb, by)
          who = target.is_a?(Character) ? target.name : "#{target.name} (#{target.id})"
          case verb
          when nil
            raise ValidationError, "#{who} has no statistics." unless l.stats?(target)

            table(l, target, who, staff: true, f: ctx.engine.presentation.format_for(ctx.session || ctx.actor))
          when "base"
            ctx.require_args!(4)
            l.set_base(target, ctx.arg(2), ctx.arg(3), by: by)
            changed(l, target, ctx.arg(2))
          when "progress"
            ctx.require_args!(4)
            l.progress(target, ctx.arg(2), ctx.arg(3), by: by)
            changed(l, target, ctx.arg(2))
          when "mod"
            ctx.require_args!(5)
            spec = { stat: ctx.arg(2), op: ctx.arg(3).downcase, value: ctx.arg(4), category: "admin",
                     source: "admin:#{ctx.account&.name || 'system'}" }
            # Then, in any order: seconds, a persistence policy, an id.
            ctx.argv.drop(5).each do |w|
              if (secs = Float(w, exception: false))
                spec[:duration] = secs
              elsif RPG::PERSISTENCE.include?(w.downcase)
                spec[:persistence] = w.downcase
              else
                spec[:id] = w
              end
            end
            mod = l.apply_modifier(target, spec, by: by)
            "Applied #{mod.id}.\n#{changed(l, target, mod.stat)}"
          when "unmod"
            ctx.require_args!(3)
            m = l.remove_modifier(target, ctx.arg(2), by: by)
            "Removed #{m.id}.\n#{changed(l, target, m.stat)}"
          when "reset"
            what = ctx.arg(2) || "all"
            n = l.reset(target, what, stat: ctx.arg(3), by: by)
            "Reset #{what} of #{n} statistic#{'s' unless n == 1} of #{who}."
          when "omit", "restore"
            ctx.require_args!(3)
            l.transaction(target, by: by) { |tx| tx.omit(ctx.arg(2), verb == "omit") }
            "#{who} #{verb == 'omit' ? 'no longer has' : 'has'} #{l.defs.stat(l.stat_id(ctx.arg(2))).name}."
          else
            stat = l.defs.find(verb) or ctx.usage!
            raise ValidationError, "#{who} has no statistics." unless l.stats?(target)

            detail(l, target, stat.id, staff: true)
          end
        end

        # An NPC or item here, or a player anywhere (by name).
        def find(ctx, word, offline: false)
          hit = ctx.find_target(word) || ctx.world.character(word.capitalize) ||
                ctx.world.players.find { |c| c.name.casecmp?(word) }
          return hit if hit
          return nil if offline && ctx.engine.players.exists?(word.to_s.downcase)

          ctx.fail!("You don't see #{word} here.")
        end

        # Players' statistics: admins. NPCs: whoever may build their area
        # (the area they are in, or their prototype's).
        def authorize!(ctx, target, what = "statistics")
          return if ctx.can?("admin")

          ctx.fail!("Only admins may inspect or change players' #{what}.") if target.is_a?(Character)
          areas = [target.room&.area, target.respond_to?(:proto_id) && ctx.world.areas[target.proto_id.to_s.split(':').first]]
          return if areas.compact.any? { |a| ctx.world.can_build?(ctx.account, a) }

          ctx.fail!("You may only inspect NPCs of areas you build.")
        end

        # -- views ---------------------------------------------------------------

        def n(v) = v.nil? ? "-" : (v.is_a?(Float) && v != v.round ? format("%.2f", v).sub(/0+\z/, "") : v.to_i.to_s)
        def signed(v) = v.to_f.negative? ? n(v) : "+#{n(v)}"

        # (1.0.0) On the formatter: categories as the game defines them; per
        # statistic its abbreviation, name, effective value, rank (in its
        # tier's colour: the rank's place on its ladder), natural value and
        # the modifiers' total (signed, in the positive or negative
        # colour). Where each modifier comes from: 'stats <statistic>'.
        # Nothing is computed here: values and ranks are the library's.
        def table(l, entity, title, staff: false, f: nil)
          rows = l.sheet(entity) or return "#{title} has no statistics."
          f ||= l.engine.presentation.format_for(entity)
          show_prog = staff || l.config("show_progression", true)
          prog = show_prog && rows.any? { |r| !r["progression"].to_f.zero? }
          b = l.block(entity)
          tier = lambda do |id|
            s = l.defs.stat(id)
            lad = s && l.defs.ladder_for(s)
            rk = b&.rank(id)
            next 0 unless lad && rk

            size = lad.kind == "levels" ? lad.max_level.to_i : lad.ranks.size
            f.tier_of(rk.index, size)
          end
          by_cat = rows.group_by { |r| r["category"] }
          order = l.defs.categories.keys + [nil]
          headers = %w[Abbr Statistic Value Rank Natural Mods] + (prog ? %w[Progress] : [])
          parts = [f.header("Statistics of #{title}")]
          all = []
          order.each do |cat|
            list = by_cat[cat] or next
            # (a category's name on its own row, in the statistic column)
            all << ["", f.subheader(cat ? l.defs.categories[cat].name : "Other"), "", "", "", ""] + (prog ? [""] : [])
            list.each do |r|
              mods = r["effective"].to_f - r["natural"].to_f
              natural = "#{n(r['natural'])}#{r['natural_rank'] && r['natural_rank'] != r['effective_rank'] ? " #{r['natural_rank']}" : ''}"
              row = [f.c(:dim, r["abbrev"]), "  #{r['name']}", n(r["effective"]), f.tier(r["effective_rank"].to_s, tier.(r["id"])),
                     r["natural"] == r["effective"] ? f.c(:dim, natural) : natural,
                     mods.abs < 1e-9 ? f.c(:dim, r["modifiers"].empty? ? "-" : "±0") : f.signed(mods)]
              row << (r["progression"].to_f.zero? ? "" : f.signed(r["progression"])) if prog
              all << row
            end
          end
          parts << f.table(all, headers: headers, align: %i[l l r l r r r], wrap: false)
          # (1.0.0) equipment ranks, where the game has them
          g = l.engine.gear
          ranks = g.enabled? && YamiMUD::Gear.holder?(entity) ? g.rank_lines(entity) : []
          parts += ["", f.subheader("Equipment"), *ranks.map { |x| "  #{x}" }] unless ranks.empty?
          parts += ["", f.hint("'stats <statistic>' for where a value comes from.")] unless staff
          f.fit(f.lines(*parts))
        end

        # One line, for small screens, screen readers and client triggers.
        def compact(l, entity)
          rows = l.sheet(entity) or return "No statistics."
          rows.map { |r| "#{r['abbrev']} #{n(r['effective'])}#{r['effective_rank'] ? " #{r['effective_rank']}" : ''}" }.join(" | ")
        end

        def detail(l, entity, stat_id, staff:)
          b = l.block(entity) or return "No statistics."
          return "#{l.defs.stat(stat_id).name}: not applicable." unless b.has?(stat_id)

          r = b.row(stat_id)
          s = l.defs.stat(stat_id)
          show_src = staff || l.config("show_sources", true)
          lines = ["{bwhite}#{s.name} (#{s.abbrev}){x}"]
          lines << "  {dim}#{s.description}{x}" unless s.description.empty?
          lines << "  Base:        #{n(r['base'])}"
          lines << "  Progression: #{signed(r['progression'])}" if staff || l.config("show_progression", true)
          lines << "  Natural:     #{n(r['natural'])}#{" (#{r['natural_rank']})" if r['natural_rank']}"
          r["modifiers"].each do |m|
            what = case m["op"]
                   when "add" then signed(m["value"])
                   when "percent" then "#{signed(m['value'])}%"
                   when "mult" then "×#{n(m['value'])}"
                   else "= #{n(m['value'])}"
                   end
            src = show_src ? " from #{ANSI.escape(Presentation::Sources.label(l.engine, m['source'], entity: entity, modifier_id: m['id']))} (#{m['category']})" : ""
            time = m["expires_in"] ? ", #{duration(m['expires_in'])} left" : ""
            lines << "  Modifier:    #{what}#{src}#{time}#{staff ? " {dim}[#{m['id']}]{x}" : ''}"
          end
          lines << "  Effective:   #{n(r['effective'])}#{" (#{r['effective_rank']})" if r['effective_rank']}"
          lines << "  Next rank at #{n(r['next_rank_at'])}" if r["next_rank_at"]
          if staff
            ex = l.explain(entity, stat_id)
            lines << "  {dim}Calculation: " + ex["trace"].map do |t|
              t["to"] ? "#{t['step']} #{n(t['from'])}→#{n(t['to'])}" : "#{t['step']} #{n(t['value'])}"
            end.join(", ") + "{x}"
          end
          lines.join("\n")
        end

        def changed(l, entity, stat)
          id = l.stat_id(stat)
          b = l.block(entity)
          s = l.defs.stat(id)
          "#{s.name}: natural #{n(b.natural(id))} #{b.rank(id, :natural)&.name}, effective #{n(b.effective(id))} " \
            "#{b.rank(id)&.name}".rstrip
        end

        def duration(secs)
          s = secs.to_i
          return "#{s}s" if s < 120
          return "#{s / 60}m" if s < 7200

          s < 172_800 ? "#{s / 3600}h" : "#{s / 86_400}d"
        end

        def definitions(l)
          d = l.defs
          lines = ["{bwhite}Statistics (definitions version #{d.version}){x}"]
          d.stats.each_value do |s|
            lines << format("  %-5s %-18s %-16s start %-6s range %s..%s ranks %s", s.abbrev, s.name, s.category.to_s,
                            n(s.start), n(s.min), n(s.max), s.ranks || "-")
          end
          lines << "Rank ladders: #{d.ladders.keys.join(', ')}"
          lines << "Modifier definitions: #{d.modifiers.keys.join(', ').then { |x| x.empty? ? 'none' : x }}"
          lines << "Policy: order #{d.policy.order.join(' → ')}, percent #{d.policy.percent_mode}, " \
                   "rounding #{d.policy.rounding} #{d.policy.decimals}"
          d.problems.each { |p| lines << "{red}problem: #{p}{x}" }
          lines.join("\n")
        end
      end
    end
  end
end
