# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # (1.0.16) 'autotech': a player's automatic techniques (Combat::AutoTech).
      module AutoTechCommands
        module_function

        USAGE = "autotech [on|off] | add <technique> | remove|enable|disable <technique> | priority <technique> <n> | " \
                "condition <technique> <condition|always> | target <technique> <who> | reserve <resource> <n%|off> | " \
                "reserve override <technique> on|off | refresh <technique> on|off | ultimates on|off | announce on|off | clear"

        def register(r)
          r.register("autotech", aliases: %w[autotechs], category: "combat", usage: USAGE,
                                 help: "Techniques used for you in a fight, in your order, when their conditions hold.") do |ctx|
            at = ctx.engine.autotech
            ctx.fail!("Automatic techniques aren't allowed here.") unless at.permitted?
            me = ctx.actor
            ctx.fail!("Only a character can have automatic techniques.") unless me.is_a?(Character)

            handle(ctx, at, me, ctx.argv)
          end
          r.register("rotation", aliases: %w[rotations], category: "combat",
                                 usage: "rotation | rotation create|save|load|delete|inspect <name> | rotation rename <old> <new>",
                                 help: "Named sets of automatic techniques to switch between, even in a fight.") do |ctx|
            at = ctx.engine.autotech
            ctx.fail!("Automatic techniques aren't allowed here.") unless at.permitted?
            ctx.fail!("Only a character can have rotations.") unless ctx.actor.is_a?(Character)
            rotation(ctx, at, ctx.actor)
          end
        end

        # The subcommands, for the player's own list or (comp) a companion's.
        def handle(ctx, at, me, argv, comp: nil)
          sub = argv[0]&.downcase
          rest = argv.drop(1)
          hold = ->(x) { comp ? (x["companions"][comp.id] ||= { "on" => false, "entries" => [] }) : x }
          own_only = %w[reserve reserves ultimates ultimate announce messages]
          ctx.fail!("That is set for you, not for each companion ('autotech #{sub} ...').") if comp && own_only.include?(sub)
          who = comp ? "#{comp.name}'s automatic techniques" : "Automatic techniques"
          case sub
          when nil, "status", "list", "show" then ctx.reply(comp ? companion_table(at, me, comp) : table(at, me))
          when "on", "off"
            at.update(me) { |d| hold.(d)["on"] = sub == "on" }
            ctx.reply(sub == "on" ? "#{who} are on: used in a fight, in your order." : "#{who} are off.")
          when "add"
            d = comp ? companion_tech!(ctx, at, comp, rest.join(" ")) : tech!(ctx, at, me, rest.join(" ")).first
            ctx.fail!("#{d.name} is never used automatically.") if at.restricted?(d)
            data = at.data(me)
            list = hold.(data)["entries"]
            ctx.fail!("#{d.name} is in the list already.") if list.any? { |e| e["id"] == d.id }
            ctx.fail!("That list has #{at.max_entries} techniques already ('remove' one).") if list.size >= at.max_entries

            pri = (list.map { |x| x["priority"] }.max || 0) + 1
            at.update(me) { |x| hold.(x)["entries"] << at.normal_entry("id" => d.id, "priority" => pri) }
            note = d["automation"].to_s == "permission" && !data["ultimates"] ? " It is an ultimate: it is used only with 'autotech ultimates on'." : ""
            off = hold.(data)["on"] ? "" : " (They are off: '#{comp ? "companion autotech #{comp.name.split.last.downcase} on" : 'autotech on'}'.)"
            ctx.reply("#{d.name} is #{ordinal(pri)} in #{comp ? "#{comp.name}'s" : 'your'} automatic techniques.#{note}#{off}")
          when "remove", "delete"
            d = configured!(ctx, at, me, rest.join(" "), comp)
            at.update(me) { |x| hold.(x)["entries"].reject! { |e| e["id"] == d.id } }
            ctx.reply("#{d.name} is no longer used automatically.")
          when "enable", "disable"
            d = configured!(ctx, at, me, rest.join(" "), comp)
            at.update(me) { |x| hold.(x)["entries"].find { |e| e["id"] == d.id }["on"] = sub == "enable" }
            ctx.reply("#{d.name} is #{sub == 'enable' ? 'enabled' : 'disabled (kept in its place)'}.")
          when "priority", "order"
            n = rest.last.to_s
            ctx.fail!("Usage: ... priority <technique> <number>") unless n.match?(/\A\d{1,2}\z/) && rest.size >= 2
            d = configured!(ctx, at, me, rest[0..-2].join(" "), comp)
            at.update(me) do |x|
              h = hold.(x)
              mine = h["entries"].find { |e| e["id"] == d.id }
              others = h["entries"].reject { |e| e["id"] == d.id }
              others.insert((n.to_i - 1).clamp(0, others.size), mine)
              others.each_with_index { |e, i| e["priority"] = i + 1 }
              h["entries"] = others
            end
            ctx.reply("#{d.name} is now #{ordinal(n.to_i.clamp(1, hold.(at.data(me))['entries'].size))}.")
          when "condition", "when", "if"
            d, words = configured_prefix!(ctx, at, me, rest, comp)
            cond = words.join(" ").strip
            ctx.fail!("Usage: ... condition <technique> <condition> (as 'self.hp < 40%'), or 'always'.") if cond.empty?
            if %w[always none clear].include?(cond.downcase)
              at.update(me) { |x| hold.(x)["entries"].find { |e| e["id"] == d.id }["when"] = nil }
              return ctx.reply("#{d.name} is used whenever it can be.")
            end
            begin
              at.rules.parse(cond)
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            at.update(me) { |x| hold.(x)["entries"].find { |e| e["id"] == d.id }["when"] = cond.downcase }
            ctx.reply("#{d.name} is used when #{cond.downcase}.")
          when "target"
            d, words = configured_prefix!(ctx, at, me, rest, comp)
            w = words.join(" ").downcase
            if %w[default auto own].include?(w)
              at.update(me) { |x| hold.(x)["entries"].find { |e| e["id"] == d.id }["target"] = nil }
              return ctx.reply("#{d.name} picks its own target.")
            end
            pref = YamiMUD::Combat::AutoTech::TARGETS.key?(w) ? w : YamiMUD::Combat::AutoTech::TARGET_WORDS[w]
            ctx.fail!("Whom? #{YamiMUD::Combat::AutoTech::TARGETS.keys.join(', ')}, or default.") unless pref
            ctx.fail!("Only a companion's technique can be for its owner.") if pref == "owner" && !comp
            k = at.kind_of(d)
            ctx.fail!("#{d.name} finds its own targets.") if k == :area
            ctx.fail!("#{d.name} #{k == :enemy ? 'is for enemies' : 'is for allies'}: #{pref} doesn't fit.") if YamiMUD::Combat::AutoTech::TARGETS[pref] != k
            ctx.fail!("#{d.name} is only for itself.") if d["auto_target"].to_s == "self" && pref != "self"

            at.update(me) { |x| hold.(x)["entries"].find { |e| e["id"] == d.id }["target"] = pref }
            ctx.reply("#{d.name}: #{YamiMUD::Combat::AutoTech::TARGET_NAMES[pref].downcase}.")
          when "reserve", "reserves"
            reserve(ctx, at, me, rest)
          when "refresh"
            d, words = configured_prefix!(ctx, at, me, rest, comp)
            v = onoff!(ctx, words.first)
            at.update(me) { |x| hold.(x)["entries"].find { |e| e["id"] == d.id }["refresh"] = v }
            ctx.reply(v ? "#{d.name} is used again while it is still in effect." : "#{d.name} is not used while it is still in effect.")
          when "ultimates", "ultimate"
            v = onoff!(ctx, rest.first)
            at.update(me) { |x| x["ultimates"] = v }
            ctx.reply(v ? "Ultimates in your lists may be used automatically." : "Ultimates are never used automatically.")
          when "announce", "messages"
            v = onoff!(ctx, rest.first)
            at.update(me) { |x| x["announce"] = v }
            ctx.reply(v ? "Each automatic use is marked [auto]." : "Automatic uses are no longer marked.")
          when "clear"
            at.update(me) { |x| hold.(x)["entries"] = [] }
            ctx.reply("#{who} are cleared#{comp ? '' : ' (settings and reserves kept)'}.")
          else
            ctx.fail!("Usage: #{USAGE}")
          end
        ensure
          if ctx.actor.is_a?(Character)
            YamiMUD.best_effort("autotech protocol") do
              at.send_protocol(ctx.actor, force: true)
            end
          end
        end

        def onoff!(ctx, w)
          case w.to_s.downcase
          when "on", "yes", "true" then true
          when "off", "no", "false" then false
          else ctx.fail!("On or off?")
          end
        end

        def ordinal(n) = "#{n}#{n % 100 / 10 == 1 ? 'th' : { 1 => 'st', 2 => 'nd', 3 => 'rd' }.fetch(n % 10, 'th')}"

        def tech!(ctx, at, me, words)
          d, msg = ctx.engine.shortcuts.find(me, words)
          ctx.fail!(msg) unless d
          [d, nil]
        end

        def entries_of(at, me, comp)
          d = at.data(me)
          comp ? Array(d["companions"].dig(comp.id, "entries")) : d["entries"]
        end

        # A technique a companion can use, by name or the start of one.
        def companion_tech!(ctx, at, comp, words)
          list = at.companion_candidates(comp)
          ctx.fail!("#{comp.name} has no techniques to use yet.") if list.empty?
          d, msg = ctx.engine.shortcuts.find(ctx.actor, words, among: list)
          ctx.fail!(msg.to_s.sub("You know no technique", "#{comp.name} knows no technique")) unless d
          d
        end

        # A technique in their list, by name, shortcut or the start of a name.
        def configured!(ctx, at, me, words, comp = nil)
          list = entries_of(at, me, comp).filter_map { |e| at.combat.defs.get(:action, e["id"]) }
          ctx.fail!("That list is empty ('add <technique>').") if list.empty?
          d, msg = ctx.engine.shortcuts.find(me, words, among: list)
          ctx.fail!(msg.to_s.sub("You know no technique", "No technique in your list is")) unless d
          d
        end

        # The longest run of leading words that names one of their entries.
        def configured_prefix!(ctx, at, me, words, comp = nil)
          ctx.fail!("Which technique?") if words.empty?
          list = entries_of(at, me, comp).filter_map { |e| at.combat.defs.get(:action, e["id"]) }
          ctx.fail!("That list is empty ('add <technique>').") if list.empty?
          words.size.downto(1) do |n|
            d, = ctx.engine.shortcuts.find(me, words.first(n).join(" "), among: list)
            return [d, words.drop(n)] if d
          end
          ctx.fail!("No technique in your list is called #{words.first}.")
        end

        def reserve(ctx, at, me, rest)
          if rest.first.to_s.downcase == "override"
            d, words = configured_prefix!(ctx, at, me, rest.drop(1))
            v = onoff!(ctx, words.first)
            at.update(me) { |x| at.entry(x, d.id)["override"] = v }
            return ctx.reply(v ? "#{d.name} may dip below your reserves (never below what it costs)." : "#{d.name} keeps to your reserves.")
          end
          if rest.empty?
            r = at.data(me)["reserves"]
            return ctx.reply(r.empty? ? "No reserves: techniques may spend all you have." : "Reserves: #{r.map { |k, v| "#{k} #{v.round}%" }.join(', ')}.")
          end
          res = at.rules.class::RES_WORDS[rest.first.downcase] || rest.first.downcase
          ctx.fail!("'#{rest.first}' isn't a resource here (#{at.rules.resources.join(', ')}).") unless at.rules.resources.include?(res)
          v = rest[1].to_s.downcase
          if %w[off none 0 0%].include?(v)
            at.update(me) { |x| x["reserves"].delete(res) }
            return ctx.reply("No #{res} reserve.")
          end
          ctx.fail!("Usage: autotech reserve #{res} <percent> (as 'autotech reserve #{res} 25%')") unless v.match?(/\A\d{1,2}%?\z/)

          at.update(me) { |x| x["reserves"][res] = v.to_i.to_f }
          ctx.reply("Automatic techniques keep #{v.to_i}% of your #{res}.")
        end

        def rotation(ctx, at, me)
          sub = ctx.arg(0)&.downcase
          name = ctx.argv.drop(1).join(" ")
          case sub
          when nil, "list"
            d = at.data(me)
            names = at.profile_names(me)
            return ctx.reply(names.empty? ? "No rotations saved: 'rotation create <name>' keeps your automatic techniques as one." :
              "Rotations: #{names.map { |n| n.casecmp?(d['profile'].to_s) ? "{bold}#{n}{x} (in use)" : n }.join(', ')}. 'rotation load <name>' switches.")
          when "create", "new"
            ctx.fail!("Usage: rotation create <name>") if name.empty?
            at.save_profile(me, name, create: true)
            ctx.reply("Rotation #{name} keeps your automatic techniques as they are now; it is the one in use.")
          when "save"
            name = at.data(me)["profile"].to_s if name.empty?
            ctx.fail!("Save as what? 'rotation save <name>'") if name.empty?
            at.save_profile(me, name)
            ctx.reply("Rotation #{name} saved.")
          when "load", "use", "switch"
            ctx.fail!("Usage: rotation load <name>") if name.empty?
            p = at.load_profile(me, name)
            ctx.reply("Rotation #{p['name']} is in use (cooldowns and what you are doing are unchanged).")
          when "delete", "remove"
            ctx.fail!("Usage: rotation delete <name>") if name.empty?
            p = at.delete_profile(me, name)
            ctx.reply("Rotation #{p['name']} is deleted.")
          when "rename"
            ctx.fail!("Usage: rotation rename <old> <new>") if ctx.argv.size < 3
            names = at.profile_names(me)
            words = ctx.argv.drop(1)
            old = nil
            (words.size - 1).downto(1) { |k| (old = words.first(k).join(" ")) && break if names.any? { |n| n.casecmp?(words.first(k).join(" ")) } }
            old ||= words.first
            newn = words.drop(old.split.size).join(" ")
            was = at.rename_profile(me, old, newn)
            ctx.reply("Rotation #{was} is now #{newn}.")
          when "inspect", "show"
            ctx.fail!("Usage: rotation inspect <name>") if name.empty?
            d = at.data(me)
            p = at.find_profile(d, name) or ctx.fail!("You have no rotation called #{name}.")
            ctx.reply(profile_text(at, p))
          else
            ctx.fail!("Usage: rotation | rotation create|save|load|delete|inspect <name> | rotation rename <old> <new>")
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        ensure
          YamiMUD.best_effort("autotech protocol") { at.send_protocol(me, force: true) } if me.is_a?(Character)
        end

        def profile_text(at, p)
          lines = ["{bwhite}Rotation #{p['name']}{x}"]
          list = at.normal_entries(p["entries"])
          lines << "  (no techniques)" if list.empty?
          list.each_with_index do |e, i|
            d = at.combat.defs.get(:action, e["id"])
            lines << format("  %-2d %-22s %s%s%s", i + 1, d ? d.name : "(gone)", at.rules.describe(e["when"]),
                            e["target"] ? ", #{YamiMUD::Combat::AutoTech::TARGET_NAMES[e['target']].downcase}" : "", e["on"] ? "" : " (disabled)")
          end
          res = (p["reserves"] || {}).map { |k, v| "#{k} #{v.to_f.round}%" }
          lines << "  Reserves: #{res.empty? ? 'none' : res.join(', ')}; ultimates #{p['ultimates'] ? 'on' : 'off'}"
          comps = (p["companions"] || {}).count { |_, c| Array(c["entries"]).any? }
          lines << "  Companions' lists: #{comps}" if comps.positive?
          lines.join("\n")
        end

        def companion_table(at, me, comp)
          d = at.data(me)
          cd = d["companions"][comp.id] || { "on" => false, "entries" => [] }
          cur = comp.respond_to?(:fighter) ? comp.fighter&.target : nil
          lines = ["{bwhite}#{comp.name}'s automatic techniques{x}: #{cd['on'] ? '{bgreen}on{x}' : '{yellow}off{x}'}"]
          lines << "  None yet: 'companion autotech #{comp.name.split.last.downcase} add <technique>'." if cd["entries"].empty?
          at.normal_entries(cd["entries"]).each_with_index do |e, i|
            defn = at.combat.defs.get(:action, e["id"])
            st, _, extra = at.judge(comp, d, e, cur, dry: !cur.nil?, outside: cur.nil?, owner: me)
            lines << format("  %-2d %-22s %-16s ", i + 1, defn ? defn.name : "(gone)", at.rules.describe(e["when"])[0, 16]) + at.status_word(st, extra)
          end
          lines << "{dim}Its behavior mode still decides whether it fights; its own resources and cooldowns are used.{x}"
          lines.join("\n")
        end

        # The status box.
        def table(at, me)
          d = at.data(me)
          sc = at.engine.shortcuts
          f = me.respond_to?(:fighter) ? me.fighter : nil
          current = f&.target
          w = 64
          rule = "+#{'-' * (w - 2)}+"
          row = ->(t) { "| #{t}#{' ' * [w - 4 - ANSI.visible_length(t), 0].max} |" }
          out = [rule, row.("{bold}AUTOMATIC TECHNIQUES{x}".then { |t| (' ' * ((w - 4 - 20) / 2)) + t }), rule]
          profile = d["profile"] ? d["profile"].to_s : "(unsaved)"
          out << row.("Status: #{d['on'] ? '{bgreen}ON{x}' : '{yellow}OFF{x}'}#{' ' * 14}Rotation: #{profile[0, 18]}")
          out << rule
          if d["entries"].empty?
            out << row.("None yet: 'autotech add <technique>'.")
          else
            out << row.("{dim}#  Technique            Alias Condition      Status{x}")
            d["entries"].each_with_index do |e, i|
              defn = at.combat.defs.get(:action, e["id"])
              st, _, extra = at.judge(me, d, e, current, dry: !current.nil?, outside: current.nil?)
              name = defn ? defn.name : "(gone)"
              alias_w = defn ? (sc.own(me).select { |_, v| v == defn.id }.keys + sc.defaults_of(defn.id)).first.to_s.upcase : ""
              cond = at.rules.describe(e["when"])
              stw = at.status_word(st, extra)
              color = st == :ready ? "{bgreen}" : (%i[disabled gone restricted ultimate].include?(st) ? "{dim}" : "{yellow}")
              out << row.(format("%-2d %-20s %-5s %-14s ", i + 1, name[0, 20], alias_w[0, 5], cond[0, 14]) + "#{color}#{stw[0, 18]}{x}")
            end
          end
          out << rule
          res = d["reserves"].map { |k, v| "#{k.capitalize} reserve: #{v.round}%" }
          out << row.(res.empty? ? "Reserves: none" : res.join("  ")[0, w - 4])
          out << row.("Ultimate automation: #{d['ultimates'] ? 'Enabled' : 'Disabled'}")
          out << rule
          out << "{dim}#{current ? 'Statuses are as of now.' : 'Outside a fight: conditions and targets wait for one.'}{x}"
          out.join("\n")
        end
      end
    end
  end
end
