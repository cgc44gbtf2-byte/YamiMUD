# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Companion commands (Companions::System). They exist in every world
      # and answer "There are no companions in this world." until a content
      # pack defines some. None can be abbreviated. "tame" and "feed" are
      # the vehicle commands' too: a creature a companion acquisition
      # covers (or a companion) is the companion system's, a mount without
      # one stays the vehicles'.
      #
      # Irreversible actions (release, rebirth, ascension, fusion) say what
      # they will do and need "confirm" at the end.
      module CompanionCommands
        module_function

        SUBS = %w[status active summon dismiss rename follow stay behavior mode attack defend guard scout patrol feed tend train
                  equip unequip inventory abilities learn forget statistics stats bond evolve devolve ascend rebirth synchronize sync
                  unsync store retrieve release give accept buy offers recruit restore fuse augment breed lend autotech].freeze

        def register(r)
          r.register("companions", aliases: %w[pets], priority: 0, abbrev: false, category: "companions", usage: "companions",
                                   help: "Your companions: pets, familiars, summons, mounts and hirelings.") do |ctx|
            run(ctx) { list(ctx, sys(ctx), ctx.actor) }
          end
          r.register("companion", aliases: %w[pet comp], priority: 0, abbrev: false, category: "companions",
                                  usage: "companion <#{SUBS.first(28).join('|')}|...> [companion] [args]",
                                  help: "Look after and command a companion. 'companion status wolf', 'companion behavior wolf aggressive', " \
                                        "'companion attack wolf bandit', 'companion release wolf confirm'. 'help companions' lists all.") do |ctx|
            run(ctx) { companion(ctx, sys(ctx), ctx.actor) }
          end
          r.register("capture", priority: 0, abbrev: false, category: "companions", usage: "capture <creature>",
                                help: "Try to capture a weakened creature (with the right tool).") do |ctx|
            run(ctx) { acquire(ctx, sys(ctx), ctx.actor, "capture") }
          end
          r.register("hatch", aliases: %w[incubate], priority: 0, abbrev: false, category: "companions", usage: "hatch <egg>",
                              help: "Start keeping an egg warm, or hatch it when it is ready.") do |ctx|
            run(ctx) { hatch(ctx, sys(ctx), ctx.actor) }
          end
          # (admins: every companion is a player's; "cadmin" is combatadmin's)
          r.register("companionadmin", aliases: %w[compadmin], capability: "admin", abbrev: false, category: "building",
                                       usage: "companionadmin [list|show <id>|grant <player> <template>|level <id> <n>|bond <id> <n>|" \
                                              "release <id>|recover <id>|stats]",
                                       help: "Inspect and manage companions (audited).") do |ctx|
            run(ctx) { staff(ctx, sys(ctx)) }
          end
        end

        def sys(ctx)
          s = ctx.engine.companions
          ctx.fail!("There are no companions in this world.") unless s.active?
          s
        end

        def run(ctx)
          yield
        rescue ValidationError, RPG::InsufficientResource => e
          ctx.fail!(e.message)
        end

        # The vehicle commands ask first: is this the companion system's?
        def intercept(ctx, name)
          s = ctx.engine.companions
          return false unless s.active? && ctx.actor && !ctx.argv.empty?

          me = ctx.actor
          case name
          when "tame"
            target = Targeting.find(me.room.contents.select { |c| c.is_a?(Mobile) }, ctx.args) or return false
            return false unless s.acquisition_for("tame", target: target) || s.companion?(target)

            run(ctx) { acquire(ctx, s, me, "tame", target) }
            true
          when "feed"
            c = s.find_companion(me, ctx.arg(0)) or return false
            ctx.require_args!(2)
            run(ctx) do
              d = s.feed!(me, c, my_item(ctx, me, ctx.rest(1)))
              ctx.reply("You feed #{c.name}. (#{d.name}: #{s.need(c, d.id).round}/#{d['max'].to_i})")
            end
            true
          else false
          end
        end

        def my_item(ctx, me, name) = Targeting.find(me.items, name) || ctx.fail!("You aren't carrying #{name}.")

        def find_actor(ctx, me, name)
          hit = Targeting.find(me.room.contents.select { |c| c.is_a?(Actor) } - [me], name)
          hit || ctx.fail!("You don't see #{name} here.")
        end

        # `own: true` for anything permanent: a companion lent to the actor
        # (temporary control) is found, but only to say it isn't theirs.
        def pick(ctx, s, me, word, statuses = nil, own: false)
          c = s.find_companion(me, word.to_s, statuses, control: !own)
          if c.nil? && own && (lent = s.find_companion(me, word.to_s, statuses))
            ctx.fail!("#{lent.name} isn't yours: only its owner can do that.")
          end
          ctx.fail!(word.to_s.empty? ? "Which companion?" : "You have no companion called #{word}.") unless c
          c
        end

        def confirmed?(ctx) = ctx.argv.last&.casecmp?("confirm")
        def strip_confirm(words) = words.last&.casecmp?("confirm") ? words[0..-2] : words

        # -- listing -----------------------------------------------------------------------------------------

        def list(ctx, s, me)
          all = s.companions_of(me)
          return ctx.reply("You have no companions.") if all.empty?

          f = Views.format_for(me)
          rows = all.each_with_index.map do |c, i|
            t = s.template_of(c)
            where = s.status(c) == "active" ? (c.room.equal?(me.room) ? "here" : c.room&.name.to_s) : s.status(c)
            ["#{i + 1}.", c.name, t&.name || "?", s.level(c).to_s, format("%.1f", s.bond(c)), s.mode(c).to_s, where]
          end
          active = all.count { |c| s.status(c) == "active" }
          # (1.0.0) a card each: name and level, kind and mode, bond; a table
          # when there are many, in compact mode and for screen readers
          if all.size <= CARD_LIMIT && !f.style.compact? && !f.sr?
            cards = all.map { |c| companion_card(s, c, me, f) }
            return ctx.reply(f.lines(f.header("Your companions", "#{active} active"), *cards,
                                     f.hint("'companion status <name>' for one.")))
          end
          ctx.reply(f.lines(f.header("Your companions", "#{active} active"),
                            f.table(rows, headers: %w[# Name Kind Level Bond Mode Where], align: %i[r l l r r l l]),
                            "", f.hint("'companion status <name>' for one.")))
        end

        CARD_LIMIT = 6

        def companion_card(s, c, me, f)
          t = s.template_of(c)
          kind = [t&.name, s.category_of(c)&.name || t&.[]("category")].compact.uniq
          where = if s.status(c) != "active" then f.c(:warn, s.status(c))
                  elsif c.room.equal?(me.room) then f.c(:dim, "here")
                  else f.c(:dim, c.room&.name.to_s)
                  end
          mode = s.mode(c).to_s
          badge = f.c(:info, f.style.unicode ? "‹ #{mode.capitalize} ›" : "[#{mode.capitalize}]")
          f.card([["{bold}#{f.c(:friendly, c.name)}{x}", "Lv. #{s.level(c)}"], [f.c(:dim, kind.join(f.style.unicode ? ' · ' : ' - ')), badge]],
                 [[nil, [["Bond", f.progress(s.bond(c).round(1), s.bond_max(c).round, size: 16, role: :friendly)], ["Where", where]]]],
                 max: 52)
        end

        # (1.0.0) In sections: who it is and what it is doing; progress
        # (level, bond and obedience as bars); condition (its own resources
        # and needs: never its owner's); abilities; equipment; ranks. Only
        # what applies to this companion is shown.
        def status_text(s, c, me)
          t = s.template_of(c)
          s.settle_care(c)
          f = Views.format_for(me)
          where = c.room.equal?(me.room) ? "here" : (c.room&.name || "away")
          state = [s.status(c), (s.temporary?(c) ? "summoned" : nil), where].compact.join(", ")
          ob = s.obedience(c, me)
          kind = [t&.name, s.category_of(c)&.name || t&.[]("category")].compact.uniq.join(f.style.unicode ? " · " : " - ")
          mode = s.mode(c).to_s
          badge = f.c(:info, f.style.unicode ? "‹ #{mode.capitalize} ›" : "[#{mode.capitalize}]")
          head = [["{bold}#{f.c(:friendly, c.name)}{x}", "Lv. #{s.level(c)}"], [f.c(:dim, kind), badge]]
          about = [["Status", state], ["Mode", "#{mode}, #{s.cd(c)['f'] ? 'following you' : 'staying'}"],
                   ["Personality", s.personality(c)&.name || "none"]]
          prog = []
          if s.level(c) < s.level_cap(c)
            prog << ["Level #{s.level(c)}/#{s.level_cap(c)}", "#{f.progress(s.cd(c)['xp'].to_f.round, s.xp_needed(c).round, size: 12, role: :accent)} xp"]
          else
            prog << ["Level #{s.level(c)}/#{s.level_cap(c)}", "the most it may reach"]
          end
          prog << ["Rebirths", s.cd(c)["rb"]] if s.cd(c)["rb"].to_i.positive?
          prog << ["Ascension", s.cd(c)["as"]] if s.cd(c)["as"].to_i.positive?
          prog << ["Bond", f.progress(s.bond(c).round(1), s.bond_max(c).round, size: 12, role: :friendly)]
          prog << ["Obedience", f.bar((ob * 100).round, 100, size: 12)]
          cond = []
          cond << ["Health", f.bar(s.health_pct(c), 100, size: 12)] if ctx_combat?(s)
          rpg = s.engine.rpg
          if rpg.resources? && (blk = rpg.block(c))
            blk.resource_ids.each do |id|
              d = rpg.defs.resource(id) or next
              next if ctx_combat?(s) && id.to_s == s.combat.vital_id(c).to_s

              m = rpg.resource_max(c, id).to_f
              cond << [d.name, f.bar(rpg.resource_value(c, id).to_f, m, size: 12)] if m.positive?
            end
          end
          s.needs(c).each do |k, v|
            cd = s.defs.care(k)
            cond << [cd&.name || k, f.bar(v, (cd&.[]("max") || 100).to_f, size: 12)]
          end
          notes = []
          notes << "Synchronized until #{Time.at(s.cd(c)['sync']['until']).utc.strftime('%H:%M:%S')} UTC" if s.synced?(c)
          notes << "Fades at #{Time.at(s.cd(c)['tmp']['until']).utc.strftime('%H:%M:%S')} UTC" if s.cd(c).dig("tmp", "until")
          notes << f.warning("Recovering#{s.cd(c).dig('rec', 'needs') ? ' (needs restoring)' : ''}") if %w[recovering dead].include?(s.status(c))
          abil = YamiMUD.best_effort("companion abilities") { s.abilities(c) } || []
          blocks = [[nil, about], ["Progress", prog], ["Condition", cond], [nil, notes],
                    ["Abilities", abil.map { |a| [a.name, f.c(:dim, a["kind"].to_s)] }]]
          g = s.engine.gear # (1.0.0: its own equipment and ranks)
          if g.enabled?
            worn = YamiMUD.best_effort("companion gear") { g.worn_items(c) } || {}
            blocks << ["Equipment", worn.map { |i, ks| [i.name, f.c(:dim, ks.map { |k| g.slot_name(k).downcase }.uniq.join(", "))] }]
            blocks << ["Ranks", g.rank_lines(c)]
          end
          f.card(head, blocks)
        end

        def ctx_combat?(s) = s.combat.enabled?

        # -- companion <sub> -----------------------------------------------------------------------------------

        def companion(ctx, s, me)
          sub = ctx.arg(0).to_s.downcase
          return list(ctx, s, me) if sub.empty?
          ctx.fail!("Usage: companion <#{SUBS.join('|')}> ...") unless SUBS.include?(sub)

          words = ctx.argv[1..] || []
          send(:"sub_#{sub}", ctx, s, me, words)
        end

        def sub_status(ctx, s, me, w) = ctx.reply(status_text(s, pick(ctx, s, me, w.join(" ")), me))

        # (1.0.16) companion autotech <companion> [on|off|add|remove|enable|disable|priority|condition|target|refresh|clear]:
        # its own automatic techniques (Combat::AutoTech), alongside its behavior mode
        def sub_autotech(ctx, s, me, w)
          ctx.fail!("Usage: companion autotech <companion> [on|off|add <technique>|remove|priority <technique> <n>|condition|target|clear]") if w.empty?
          at = ctx.engine.autotech
          ctx.fail!("Automatic techniques aren't allowed here.") unless at.permitted?
          c = pick(ctx, s, me, w[0], own: true)
          AutoTechCommands.handle(ctx, at, me, w.drop(1), comp: c)
        end

        def sub_active(ctx, s, me, w)
          if w.empty?
            act = s.active_companions(me)
            return ctx.reply(act.empty? ? "No companion is with you." : "With you: #{act.map(&:name).join(', ')}.")
          end
          c = s.summon!(me, w.join(" "))
          ctx.reply("#{c.name} is with you.")
        end

        def sub_summon(ctx, s, me, w)
          ctx.fail!("Summon what?") if w.empty?
          c = s.summon!(me, w.join(" "))
          ctx.reply("You call #{c.name} to your side.")
        end

        def sub_dismiss(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), own: true)
          s.dismiss!(me, c)
          ctx.reply("You dismiss #{c.name}.")
        end

        def sub_rename(ctx, s, me, w)
          ctx.fail!("Usage: companion rename <companion> <new name>") if w.size < 2
          c = pick(ctx, s, me, w[0], own: true)
          old = c.name
          s.rename!(me, c, w[1..].join(" "))
          ctx.reply("#{old} is now called #{c.name}.")
        end

        def sub_follow(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "active")
          s.follow!(me, c, true)
          ctx.reply("#{c.name} follows you.")
        end

        def sub_stay(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "active")
          s.follow!(me, c, false)
          ctx.reply("#{c.name} stays here.")
        end

        def sub_behavior(ctx, s, me, w)
          c = pick(ctx, s, me, w[0], "active")
          return ctx.reply("#{c.name}: #{s.mode(c)}. Modes: #{s.modes_for(c).join(', ')}.") if w.size < 2

          s.set_mode!(me, c, w[1])
          ctx.reply("#{c.name} is now #{w[1].downcase}.")
        end
        alias sub_mode sub_behavior
        module_function :sub_mode

        def sub_attack(ctx, s, me, w)
          ctx.fail!("Usage: companion attack <companion> <target> [with <ability>]") if w.size < 2
          c = pick(ctx, s, me, w[0], "active")
          rest = w[1..].join(" ")
          target_name, ability = rest.split(/\s+with\s+/i, 2)
          target = find_actor(ctx, me, target_name)
          s.attack!(me, c, target, ability: ability)
          ctx.reply("#{c.name} goes for #{target.name}!")
        end

        def sub_defend(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "active")
          s.set_mode!(me, c, "protective")
          ctx.reply("#{c.name} stays close, ready to defend you.")
        end

        def sub_guard(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "active")
          s.guard!(me, c)
          ctx.reply("#{c.name} stands guard here.")
        end

        def sub_scout(ctx, s, me, w)
          ctx.fail!("Usage: companion scout <companion> <direction>") if w.size < 2
          c = pick(ctx, s, me, w[0], "active")
          s.scout!(me, c, w[1].downcase)
        end

        def sub_patrol(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "active")
          n = s.patrol!(me, c)
          ctx.reply("#{c.name} begins patrolling #{n} places around here.")
        end

        def sub_feed(ctx, s, me, w)
          ctx.fail!("Usage: companion feed <companion> <item>") if w.size < 2
          c = pick(ctx, s, me, w[0])
          d = s.feed!(me, c, my_item(ctx, me, w[1..].join(" ")))
          ctx.reply("You feed #{c.name}. (#{d.name}: #{s.need(c, d.id).round}/#{d['max'].to_i})")
        end

        def sub_tend(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "))
          list = s.tend!(me, c)
          ctx.reply("#{c.name} is looked after (#{list.map(&:name).join(', ')}).")
        end

        def sub_train(ctx, s, me, w)
          c = pick(ctx, s, me, w[0], own: true)
          g = s.growth_def(c)
          if w.size < 2
            tr = (g && g["training"] || {}).keys
            return ctx.reply(tr.empty? ? "#{c.name} can't be trained." : "Train #{c.name} in: #{tr.join(', ')}.")
          end
          got = s.train!(me, c, w[1])
          ctx.reply("You train #{c.name} in #{w[1]} (+#{got.round(2)}).")
        end

        def sub_equip(ctx, s, me, w)
          ctx.fail!("Usage: companion equip <companion> <item>") if w.size < 2
          c = pick(ctx, s, me, w[0], "active", own: true)
          ctx.fail!("#{c.name} must be here.") unless c.room.equal?(me.room)
          gear = ctx.engine.gear
          ctx.fail!("Equipment is not enabled.") unless gear.enabled?
          item = my_item(ctx, me, w[1..].join(" "))
          ctx.world.transfer(item, c, actor: me, reason: :give)
          begin
            keys = gear.equip(c, item, by: nil)
          rescue ValidationError => e
            ctx.world.transfer(item, me, actor: me, reason: :give)
            ctx.fail!(e.message.sub(/\AYou /, "#{c.name} "))
          end
          s.protocol_dirty(me)
          ctx.reply("#{c.name} now wears #{item.name} (#{keys.map { |k| gear.slot_name(k) }.join(', ')}).")
        end

        def sub_unequip(ctx, s, me, w)
          ctx.fail!("Usage: companion unequip <companion> <item>") if w.size < 2
          c = pick(ctx, s, me, w[0], "active", own: true)
          ctx.fail!("#{c.name} must be here.") unless c.room.equal?(me.room)
          item = Targeting.find(c.items, w[1..].join(" ")) || ctx.fail!("#{c.name} has no #{w[1..].join(' ')}.")
          ctx.engine.gear.unequip(c, item) if Gear::ItemData.worn?(item)
          ctx.world.transfer(item, me, actor: me, reason: :give)
          s.protocol_dirty(me)
          ctx.reply("You take #{item.name} from #{c.name}.")
        end

        def sub_inventory(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "))
          items = c.items
          return ctx.reply("#{c.name} carries nothing.") if items.empty?

          gear = ctx.engine.gear
          lines = items.map do |i|
            worn = gear.enabled? && Gear::ItemData.worn(i)
            "  #{i.name}#{worn ? " (#{Array(worn).map { |k| gear.slot_name(k) }.join(', ')})" : ''}"
          end
          ctx.reply(["#{c.name} carries:", *lines].join("\n"))
        end

        def sub_abilities(ctx, s, me, w)
          c = pick(ctx, s, me, w[0])
          return sub_learn(ctx, s, me, [w[0], *w[2..]]) if w[1]&.casecmp?("learn")
          return sub_forget(ctx, s, me, [w[0], *w[2..]]) if w[1]&.casecmp?("forget")

          known = s.abilities(c)
          lines = ["#{c.name}'s abilities#{s.slots_max(c) ? " (#{s.slots_used(c)}/#{s.slots_max(c)} slots)" : ''}:"]
          lines += known.map do |a|
            uses = s.cd(c)["mu"]&.[](a.id).to_i
            tier = s.tier(a, uses)
            "  #{a.name} (#{a['kind'] || 'active'})#{uses.positive? ? ", used #{uses}" : ''}#{tier && tier['name'] ? ", #{tier['name']}" : ''}"
          end
          lines << "  (none)" if known.empty?
          more = s.learnable(c).reject { |a| known.include?(a) }
          unless more.empty?
            lines << "Can learn:"
            more.each do |a|
              ok, why = s.can_learn?(c, a)
              lines << "  #{a.name}#{ok ? ' (ready)' : " — #{why}"}"
            end
          end
          ctx.reply(lines.join("\n"))
        end

        def sub_learn(ctx, s, me, w)
          ctx.fail!("Usage: companion learn <companion> <ability>") if w.size < 2
          c = pick(ctx, s, me, w[0], own: true)
          a = s.learn!(c, w[1..].join(" "))
          ctx.reply("#{c.name} learns #{a.name}.")
        end

        def sub_forget(ctx, s, me, w)
          ctx.fail!("Usage: companion forget <companion> <ability>") if w.size < 2
          c = pick(ctx, s, me, w[0], own: true)
          a = s.defs.find(:ability, w[1..].join(" ")) || ctx.fail!("No such ability.")
          s.forget!(c, a.id)
          ctx.reply("#{c.name} forgets #{a.name}.")
        end

        def sub_statistics(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "))
          rpg = ctx.engine.rpg
          ctx.fail!("This world has no statistics.") unless rpg.enabled? && rpg.block(c)
          lines = ["#{c.name}'s statistics:"]
          rpg.defs.stats.each_value do |st|
            next unless s.shown_stat?(c, st.id)

            base = rpg.block(c).base(st.id).to_f
            eff = rpg.value(c, st.id).to_f
            lines << format("  %-18s %7.1f%s", st.name, eff, eff.round(1) == base.round(1) ? "" : " (base #{base.round(1)})")
          end
          (rpg.resource_sheet(c) || []).each do |r|
            id = r["id"] || r[:id]
            lines << format("  %-18s %7.1f / %.1f", r["name"] || id, r["value"].to_f, r["max"].to_f)
          end
          ctx.reply(lines.join("\n"))
        end
        alias sub_stats sub_statistics
        module_function :sub_stats

        def sub_bond(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "))
          lines = ["Your bond with #{c.name}: #{s.bond(c).round(1)}/#{s.bond_max(c).round}"]
          ms = (s.bond_def(c) || {})["milestones"] || {}
          ms.sort_by { |k, _| k.to_f }.each do |k, m|
            lines << "  #{Array(s.cd(c)['bm']).include?(k.to_s) ? '*' : ' '} #{k.to_f.round}: #{m['name'] || k}#{m['description'] ? " — #{m['description']}" : ''}"
          end
          ctx.reply(lines.join("\n"))
        end

        def sub_evolve(ctx, s, me, w)
          c = pick(ctx, s, me, w[0], own: true)
          if w.size < 2
            opts = s.evolution_options(me, c)
            return ctx.reply("#{c.name} has no further forms.") if opts.empty?

            lines = ["#{c.name} could become:"]
            # (1.0.13) its name and what it means, never an id
            opts.each do |e, ok, why|
              lines << "  #{s.defs.template(e['to'])&.name || e.name}#{ok ? ' — ready' : " — #{why}"}#{e['costs'] ? ", costs #{s.costs_text(e['costs'])}" : ''}"
              lines << "      #{e['description']}" unless e["description"].to_s.empty?
            end
            lines << "Choose one: companion evolve #{c.name.split.last.downcase} <form>." if opts.size > 1
            return ctx.reply(lines.join("\n"))
          end
          return sub_devolve(ctx, s, me, [w[0]]) if w[1].casecmp?("revert")

          e = s.evolve!(me, c, w[1..].join(" "))
          ctx.reply("#{c.name} evolves into #{s.defs.template(e['to'])&.name}!")
        end

        def sub_devolve(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), own: true)
          t = s.devolve!(me, c)
          ctx.reply("#{c.name} returns to its earlier form: #{t.name}.")
        end

        def sub_ascend(ctx, s, me, w) = transform(ctx, s, me, w, :ascension)
        def sub_rebirth(ctx, s, me, w) = transform(ctx, s, me, w, :rebirth)

        def transform(ctx, s, me, w, kind)
          c = pick(ctx, s, me, strip_confirm(w).join(" "), own: true)
          d = s.rebirth_def(c, kind) or ctx.fail!("#{c.name} can't #{kind == :ascension ? 'ascend' : 'be reborn'}.")
          unless confirmed?(ctx)
            what = kind == :ascension ? "ascend to tier #{s.cd(c)['as'].to_i + 1}" : "be reborn at level 1 (keeping #{(d['retain'].to_f * 100).round}% of its growth)"
            return ctx.reply("#{c.name} would #{what}#{d['costs'] ? ", for #{s.costs_text(d['costs'])}" : ''}. This can't be undone. " \
                             "Add 'confirm' to do it.")
          end
          s.rebirth!(me, c, kind)
          ctx.reply(kind == :ascension ? "#{c.name} ascends!" : "#{c.name} is reborn.")
        end

        def sub_synchronize(ctx, s, me, w)
          c = pick(ctx, s, me, w[0], "active", own: true)
          d = s.synchronize!(me, c, w[1])
          ctx.reply("You and #{c.name} move as one (#{d.name}, #{d['duration'].to_i}s).")
        end
        alias sub_sync sub_synchronize
        module_function :sub_sync

        def sub_unsync(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), own: true)
          ctx.fail!("You aren't synchronized with #{c.name}.") unless s.synced?(c)
          s.end_sync!(c, reason: :ended)
        end

        def sub_store(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "active", own: true)
          sd = s.store!(me, c)
          fee = (sd["fee"] || {}).map { |cur, n| "#{n} #{cur}" }.join(", ")
          ctx.reply("You leave #{c.name} at #{sd.name}.#{fee.empty? ? '' : " (#{fee} a day)"}")
        end

        def sub_retrieve(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), "stored", own: true)
          fee = s.storage_fee(c)
          s.retrieve!(me, c)
          ctx.reply("You take #{c.name} out#{fee.any? { |_, n| n.positive? } ? " (paid #{fee.map { |k, v| "#{v} #{k}" }.join(', ')})" : ''}.")
        end

        def sub_release(ctx, s, me, w)
          c = pick(ctx, s, me, strip_confirm(w).join(" "), own: true)
          return ctx.reply("Release #{c.name} for good? It won't be yours again. Add 'confirm' to do it.") unless confirmed?(ctx)

          s.release!(me, c)
          ctx.reply("You release #{c.name}.")
        end

        def sub_give(ctx, s, me, w)
          ctx.fail!("Usage: companion give <companion> <player> [price currency]") if w.size < 2
          c = pick(ctx, s, me, w[0], own: true)
          to = find_actor(ctx, me, w[1])
          price = w[2]&.to_f
          s.offer!(me, c, to, price: price, currency: w[3])
          to.send_text("#{me.name} offers you #{c.name}#{price ? " for #{price.ceil} #{w[3]}" : ''}. Type 'companion accept' to take it.")
          ctx.reply("You offer #{c.name} to #{to.name}.")
        end

        # Temporary control: someone here may command it for a while (it
        # stays yours: they can't give it away, release or stable it).
        def sub_lend(ctx, s, me, w)
          ctx.fail!("Usage: companion lend <companion> <player> <minutes> | companion lend <companion> back") if w.size < 2
          c = pick(ctx, s, me, w[0], own: true)
          ctx.fail!("That isn't yours to lend.") unless s.owner_id(c) == me.id
          if w[1].casecmp?("back")
            s.control!(c, me, 0)
            return ctx.reply("#{c.name} answers to you alone again.")
          end
          to = find_actor(ctx, me, w[1])
          mins = Float(w[2].to_s, exception: false) || ctx.fail!("For how many minutes?")
          ctx.fail!("Between 1 and 1440 minutes.") unless mins.between?(1, 1440)
          s.control!(c, to, mins * 60)
          to.send_text("#{me.name} lends you #{c.name} for #{mins.round} minutes.")
          ctx.reply("#{c.name} will obey #{to.name} for #{mins.round} minutes.")
        end

        def sub_accept(ctx, s, me, _w)
          c = s.accept_offer!(me)
          ctx.reply("#{c.name} is yours now.")
        end

        def sub_offers(ctx, s, me, _w)
          pairs = s.offer_here(me, %w[purchase craft manufacture])
          return ctx.reply("Nothing is offered here.") if pairs.empty?

          ctx.reply((["Offered here:"] + pairs.map { |a, t| "  #{t.name} (#{a['method']}): #{s.costs_text(a['costs'])}" }).join("\n"))
        end

        def sub_buy(ctx, s, me, w)
          ctx.fail!("Buy which?") if w.empty?
          c = s.buy!(me, w.join(" "))
          ctx.reply("#{c.name} is yours.")
        end

        def sub_recruit(ctx, s, me, w)
          c = s.recruit!(me, find_actor(ctx, me, w.join(" ")))
          ctx.reply("#{c.name} joins you.")
        end

        def sub_restore(ctx, s, me, w)
          c = pick(ctx, s, me, w.join(" "), own: true)
          s.restore!(me, c)
          ctx.reply("#{c.name} is being restored.")
        end

        def sub_fuse(ctx, s, me, w)
          ws = strip_confirm(w)
          ctx.fail!("Usage: companion fuse <companion> <companion> [confirm]") if ws.size < 2
          list = ws.first(4).map { |x| pick(ctx, s, me, x, own: true) }
          return ctx.reply("Fuse #{list.map(&:name).join(' and ')}? They will become one; this can't be undone. Add 'confirm' to do it.") unless confirmed?(ctx)

          c = s.fuse!(me, list)
          ctx.reply("They become one: #{c.name}.")
        end

        def sub_augment(ctx, s, me, w)
          ctx.fail!("Usage: companion augment <companion> <item>") if w.size < 2
          c = pick(ctx, s, me, w[0], own: true)
          s.augment!(me, c, my_item(ctx, me, w[1..].join(" ")))
          ctx.reply("#{c.name} is augmented.")
        end

        def sub_breed(ctx, s, me, w)
          ctx.fail!("Usage: companion breed <companion> <companion>") if w.size < 2
          out = s.breed!(me, pick(ctx, s, me, w[0], own: true), pick(ctx, s, me, w[1], own: true))
          ctx.reply(out.is_a?(Item) ? "You have #{out.name}." : "#{out.name} is born.")
        end

        # -- tame, capture, hatch -----------------------------------------------------------------------------

        def acquire(ctx, s, me, method, target = nil)
          ctx.require_args!
          target ||= Targeting.find(me.room.contents.select { |c| c.is_a?(Mobile) }, ctx.args) || ctx.fail!("You don't see #{ctx.args} here.")
          s.tame!(me, target, method: method)
        end

        def hatch(ctx, s, me)
          ctx.require_args!
          egg = my_item(ctx, me, ctx.args)
          what, x = s.hatch!(me, egg)
          case what
          when :incubating then ctx.reply("You begin keeping #{egg.name} warm. It should hatch in #{duration(x)}.")
          when :waiting then ctx.reply("#{egg.name} isn't ready yet (#{duration(x)}).")
          else ctx.reply("#{egg.name} cracks open... #{x.name} is born!")
          end
        end

        def duration(sec)
          sec = sec.to_f.ceil
          return "#{sec}s" if sec < 120
          return "#{(sec / 60.0).round} minutes" if sec < 7200

          "#{(sec / 3600.0).round(1)} hours"
        end

        # -- staff ----------------------------------------------------------------------------------------------

        def staff(ctx, s)
          sub = ctx.arg(0).to_s.downcase
          case sub
          when "", "list"
            rows = []
            s.each_companion { |c| rows << "  #{c.id.ljust(24)} #{c.name[0, 18].ljust(18)} #{s.cd(c)['t'].to_s.ljust(18)} #{s.cd(c)['on'] || '-'} #{s.status(c)}" }
            ctx.reply((["Companions (#{rows.size}):"] + rows.first(200)).join("\n"))
          when "show"
            c = ctx.world.find(ctx.arg(1).to_s) || ctx.fail!("No such entity.")
            ctx.fail!("That isn't a companion.") unless s.companion?(c)
            ctx.reply(JSON.pretty_generate(s.cd(c)))
          when "grant"
            ctx.require_args!(3)
            who = ctx.world.players.find { |p| p.name.casecmp?(ctx.arg(1)) } || ctx.fail!("#{ctx.arg(1)} isn't online.")
            c = s.grant!(who, ctx.arg(2), source: "admin")
            Log.audit("COMPANION grant #{c.id} #{ctx.arg(2)} to #{who.name} by #{ctx.actor&.name}")
            ctx.reply("#{who.name} now has #{c.name}.")
          when "level", "bond"
            ctx.require_args!(3)
            c = ctx.world.find(ctx.arg(1)) || ctx.fail!("No such entity.")
            ctx.fail!("That isn't a companion.") unless s.companion?(c)
            n = Float(ctx.arg(2), exception: false) || ctx.fail!("A number, please.")
            if sub == "level"
              s.cd(c)["lvl"] = n.to_i.clamp(1, s.level_cap(c))
              s.cd(c)["xp"] = 0
            else
              s.change_bond(c, n - s.bond(c), :admin)
            end
            s.refresh(c)
            s.dirty(c)
            Log.audit("COMPANION #{sub} #{c.id} = #{n} by #{ctx.actor&.name}")
            ctx.reply("Done.")
          when "release"
            c = ctx.world.find(ctx.arg(1).to_s) || ctx.fail!("No such entity.")
            owner = s.owner_of(c) || ctx.fail!("Its owner must be online (or use purge).")
            s.cd(c)["bound"] = nil
            s.release!(owner, c)
            Log.audit("COMPANION release #{c.id} by #{ctx.actor&.name}")
            ctx.reply("Released.")
          when "recover"
            c = ctx.world.find(ctx.arg(1).to_s) || ctx.fail!("No such entity.")
            s.recover!(c, by: ctx.actor)
            ctx.reply("Recovered.")
          when "stats"
            ctx.reply(s.stats_h.map { |k, v| "  #{k}: #{v}" }.unshift("Companion statistics:").join("\n"))
          else ctx.usage!
          end
        end
      end
    end
  end
end
