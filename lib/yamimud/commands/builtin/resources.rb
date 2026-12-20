# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Resources (Universal Resource System).
      #
      #   resources [resource]                     a player's own resources
      #   rpgres <who> [resource]                  builders/admins: anyone's, with recovery details
      #   rpgres <who> set|consume|restore|max|progress|mod|unmod|reset|omit|restore ...   changes (audited)
      # Players who are not in the game: admins, through their save file
      # (RPG::Offline: refused while they are online, locked while written).
      module Resources
        module_function

        # name/aliases: rpg.resource_command and rpg.resource_aliases.
        def register(r, name: "resources", aliases: %w[vitals res])
          r.register(name, aliases: aliases, priority: 20, category: "character", usage: "#{name} [resource]",
                           help: "Show your resources (health, stamina, energy and any others): current and maximum " \
                                 "values, what changes them and how fast they recover.") do |ctx|
            own(ctx)
          end
          r.register("rpgres", aliases: %w[rres], capability: "build", category: "building",
                               usage: "rpgres <who> [resource] | rpgres <who> set|consume|restore|max|progress|mod|unmod|reset|omit|give ...",
                               help: <<~HELP.strip) do |ctx|
                                 Inspect or change resources of an NPC here (builders: in areas you build) or a player (admins;
                                 players who are not in the game are changed in their save file).
                                   rpgres <who>                               all resources
                                   rpgres <who> <resource>                    details: modifiers, recovery, thresholds
                                   rpgres <who> set <resource> <n>            set the current value
                                   rpgres <who> consume|restore <resource> <n>
                                   rpgres <who> max <resource> <n|default>    individual base maximum
                                   rpgres <who> progress <resource> <n>       add permanent capacity progression
                                   rpgres <who> mod <resource> <max|regen|decay> <add|percent|mult|override> <n> [seconds] [id]
                                   rpgres <who> unmod <modifier id>
                                   rpgres <who> reset <resource>              back to its starting value and maximum
                                   rpgres <who> omit|give <resource>          this entity lacks / has a resource
                               HELP
            staff(ctx)
          end
        end

        def lib(ctx)
          l = ctx.engine.rpg
          ctx.fail!("This game has no resources.") unless l.resources?
          l
        end

        def own(ctx)
          l = lib(ctx)
          char = ctx.actor
          ctx.fail!("Only characters have resources.") unless char.is_a?(Character)
          l.ensure_stats(char)
          if (word = ctx.arg(0))
            d = l.defs.find_resource(word) or ctx.fail!("There is no resource called #{word}.")
            ctx.fail!("You have no #{d.name.downcase}.") unless l.block(char)&.has_resource?(d.id)
            return ctx.reply(detail(l, char, d.id, staff: false))
          end
          ctx.reply(sheet(l, char, char.name))
        end

        def staff(ctx)
          l = lib(ctx)
          ctx.require_args!
          verb = ctx.arg(1)&.downcase
          by = "#{ctx.account&.name || 'system'} (#{ctx.role})"
          read = verb.nil? || l.defs.find_resource(verb)
          Statistics.on_target(ctx, ctx.arg(0), change: !read, what: "resources") { |target| staff_op(ctx, l, target, verb, by) }
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def staff_op(ctx, l, target, verb, by)
          who = target.is_a?(Character) ? target.name : "#{target.name} (#{target.id})"
          res = ctx.arg(2)
          amount = ctx.arg(3)
          case verb
          when nil
            raise ValidationError, "#{who} has no resources." if l.resource_sheet(target).to_a.empty?

            sheet(l, target, who, staff: true)
          when "set", "consume", "restore"
            ctx.require_args!(4)
            case verb
            when "set" then l.set_resource(target, res, amount, by: by)
            when "consume" then l.consume(target, res, amount, by: by)
            else l.restore(target, res, amount, by: by)
            end
            line(l, target, l.resource_id(res))
          when "max"
            ctx.require_args!(4)
            base = amount.casecmp?("default") ? false : amount
            l.modify_max(target, res, base: base, by: by)
            line(l, target, l.resource_id(res))
          when "progress"
            ctx.require_args!(4)
            l.modify_max(target, res, add_progression: amount, by: by)
            line(l, target, l.resource_id(res))
          when "mod"
            ctx.require_args!(6)
            spec = { resource: res, target: ctx.arg(3).downcase, op: ctx.arg(4).downcase, value: ctx.arg(5),
                     category: "admin", source: "admin:#{ctx.account&.name || 'system'}" }
            ctx.argv.drop(6).each do |w|
              (secs = Float(w, exception: false)) ? spec[:duration] = secs : spec[:id] = w
            end
            raise ValidationError, "mod applies to max, regen or decay" if spec[:target] == "stat"

            mod = l.apply_modifier(target, spec, by: by)
            "Applied #{mod.id}.\n#{line(l, target, mod.stat)}"
          when "unmod"
            ctx.require_args!(3)
            m = l.remove_modifier(target, res, by: by)
            "Removed #{m.id}."
          when "reset"
            ctx.require_args!(3)
            l.transaction(target, by: by) { |tx| tx.reset_resource(res) }
            line(l, target, l.resource_id(res))
          when "omit", "give"
            ctx.require_args!(3)
            l.transaction(target, by: by) { |tx| tx.omit_resource(res, verb == "omit") }
            "#{who} #{verb == 'omit' ? 'no longer has' : 'has'} #{l.defs.resource(l.resource_id(res)).name}."
          else
            d = l.defs.find_resource(verb) or ctx.usage!
            raise ValidationError, "#{who} has no #{d.name}." unless l.block(target)&.has_resource?(d.id)

            detail(l, target, d.id, staff: true)
          end
        end

        # -- views ----------------------------------------------------------------

        def n(d, v)
          r = v.to_f.round(d.decimals)
          d.decimals.zero? ? v.to_f.floor.to_s : r.to_s
        end

        def num(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(3).to_s
        def rate(v) = "#{v.positive? ? '+' : ''}#{num(v)}/s"

        def sheet(l, entity, title, staff: false)
          rows = l.resource_sheet(entity) || []
          return "#{title} has no resources." if rows.empty?

          width = l.config("bar_width", 10).to_i.clamp(3, 40) * 2
          out = [Views.heading(entity, "#{title}: resources")]
          rows.each do |r|
            d = l.defs.resource(r["id"])
            extra = []
            extra << "#{n(d, r['reserved'])} reserved" if r["reserved"].positive?
            extra << rate(r["regen"]["per_second"]) unless r["regen"]["per_second"].zero?
            extra << r["thresholds"].map { |t| d.thresholds.find { |x| x.id == t }&.name }.compact.join(", ") unless r["thresholds"].empty?
            extra << "#{r['modifiers'].size} modifier#{'s' unless r['modifiers'].size == 1}" if staff && !r["modifiers"].empty?
            out << format("  {%s}%-12s{x} %s %8s/%-8s %s", d.color, d.name, l.bar(r["value"], r["max"], width / 2),
                          n(d, r["value"]), n(d, r["max"]), extra.join("; "))
          end
          out.join("\n")
        end

        def line(l, entity, id)
          d = l.defs.resource(id)
          b = l.block(entity)
          "#{d.name}: #{n(d, b.current(id))}/#{n(d, b.max(id))}"
        end

        def detail(l, entity, id, staff:)
          d = l.defs.resource(id)
          r = l.block(entity).resource_row(id)
          out = ["{#{d.color}}#{d.name} (#{d.abbrev}){x}: #{n(d, r['value'])} of #{n(d, r['max'])}"]
          out << "  #{d.description}" unless d.description.empty?
          out << "  maximum: base #{n(d, r['base_max'])}, progression #{n(d, r['capacity_progression'])}, natural #{n(d, r['natural_max'])}, effective #{n(d, r['max'])}"
          g = r["regen"]
          rec = if g["mode"] == "interval"
                  "#{num(g['amount'])} every #{num(g['interval'])} s"
                else
                  "#{num(g['amount'])}/s"
                end
          out << "  recovery: #{rec}#{", decay #{num(g['decay'])}/s" if g['decay'].positive?}#{", after #{num(g['delay'])} s without use" if g['delay'].positive?} (net #{rate(g['per_second'])})"
          out << "  reserved: #{r['reservations'].map { |x| "#{x['token']} #{n(d, x['amount'])}" }.join(', ')}" if staff && !r["reservations"].empty?
          d.thresholds.each do |t|
            inside = r["thresholds"].include?(t.id)
            out << "  #{inside ? '{yellow}*{x}' : ' '} #{t.name}: #{t.below ? 'below' : 'above'} #{t.percent ? "#{n(d, t.at)}%" : n(d, t.at)}" \
                   "#{" (no #{t.restrict.join(', ')})" unless t.restrict.empty?}"
          end
          r["modifiers"].each do |m|
            left = m["expires_in"] ? " (#{m['expires_in'].to_i}s left)" : ""
            if staff
              out << "  #{m['id'].split(':').last}: #{m['op']} #{num(m['value'])} from #{m['source']}#{left}" # (staff: the ids)
              next
            end
            # (1.0.11) players: by name ("+20 from Second Heart"), not "ad_passive.second_heart.0: add 20 from ad_passive"
            from = ANSI.escape(Presentation::Sources.label(l.engine, m["source"], entity: entity, modifier_id: m["id"]))
            src = l.config("show_sources", true) ? " from #{from}" : ""
            what = m["op"] == "add" ? (m["value"].to_f.negative? ? num(m["value"]) : "+#{num(m['value'])}") : "#{m['op']} #{num(m['value'])}"
            out << "  #{what}#{src}#{left}"
          end
          out.join("\n")
        end
      end
    end
  end
end
