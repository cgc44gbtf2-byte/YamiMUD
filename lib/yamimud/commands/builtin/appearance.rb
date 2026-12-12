# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Appearance and identity: how you look, how others see you, whom you
      # know (docs/APPEARANCE.md). Every command answers through
      # Appearance::System, which applies visibility, concealment and
      # recognition, so none can show more than the player could see.
      module AppearanceCommands
        module_function

        def sys(ctx) = ctx.engine.appearance

        def need!(ctx)
          ctx.fail!("Appearance is not in use in this game.") unless sys(ctx).active?
        end

        def register(r)
          r.register("appearance", category: "character", usage: "appearance [<attribute> | set <attribute> <value> | options <attribute> | done | open|close <item> | services | order <service> [choice] | preview <someone> [as <observer>] | for <someone> <command>]",
                                   help: "See and set how you look. 'appearance set hair_color silver'; 'appearance done' ends character creation. " \
                                         "Staff: 'appearance for <someone> set|template|transform|untransform|modify|describe|unlock ...' and 'appearance preview'.") do |ctx|
            need!(ctx)
            appearance(ctx)
          end

          r.register("describe", category: "character", usage: "describe [self | <text> | short <text> | clear | mode generated|custom|hybrid]",
                                 help: "Your own description: 'describe self' shows what others see; text sets what you wrote about yourself.") do |ctx|
            need!(ctx)
            describe(ctx)
          end

          r.register("visible", category: "character", help: "What others can see of you right now: your description, what shows of your equipment, and what is hidden.") do |ctx|
            need!(ctx)
            visible(ctx)
          end

          r.register("introduce", category: "communication", usage: "introduce self [as <name>] [to <someone>]",
                                  help: "Tell people who you are (or who you say you are). Without 'to', everyone here who can see you.") do |ctx|
            need!(ctx)
            introduce(ctx)
          end

          r.register("remember", category: "communication", usage: "remember <someone> as <name>",
                                 help: "Remember someone you see by a name of your choosing.") do |ctx|
            need!(ctx)
            m = ctx.args.match(/\A(.+?)\s+as\s+(.+)\z/i) or ctx.usage!
            target = ctx.find_target(m[1], where: %i[room]) or ctx.fail!("You don't see them here.")
            ctx.fail!("You know who you are.") if target.equal?(ctx.actor)
            ctx.fail!("That isn't a person.") unless target.is_a?(Actor)
            name = sys(ctx).remember(ctx.actor, target, m[2])
            ctx.reply("You'll remember them as #{name}.")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("forget", category: "communication", usage: "forget <name>", help: "Forget the name you knew someone by.") do |ctx|
            need!(ctx)
            ctx.require_args!
            name = sys(ctx).forget(ctx.actor, ctx.args, ctx.room ? ctx.room.actors.reject { |a| a.equal?(ctx.actor) } : [])
            ctx.reply("You forget #{name}.")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("recognize", aliases: %w[recognise], category: "communication", usage: "recognize <someone>",
                                  help: "Study someone closely: do you know them, whatever they look like today?") do |ctx|
            need!(ctx)
            ctx.require_args!
            target = ctx.find_target(ctx.args, where: %i[room]) or ctx.fail!("You don't see them here.")
            ctx.fail!("That isn't a person.") unless target.is_a?(Actor) && !target.equal?(ctx.actor)
            result, info = sys(ctx).recognize(ctx.actor, target)
            ctx.reply(case result
                      when :known then info ? "That is #{info}." : "You don't know who that is."
                      when :detected then info ? "{bgreen}You see through it: that is #{info}!{x}" : "{bgreen}Something about them is false: they are not what they seem.{x}"
                      when :wait then "You've just studied them; give it #{info} more second#{'s' unless info == 1}."
                      else "You don't recognise them."
                      end)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("identities", category: "communication", help: "The people you know by name, and how you came to know them.") do |ctx|
            need!(ctx)
            list = sys(ctx).identities(ctx.actor)
            next ctx.reply("You don't know anyone by name yet.") if list.empty?

            rows = list.map { |x| [x["name"], x["how"], x["at"] ? Time.at(x["at"]).utc.strftime("%Y-%m-%d") : ""] }
            ctx.reply("{bwhite}People you know:{x}\n#{Views.table(rows, %w[Name How Since])}")
          end

          r.register("disguise", category: "character", usage: "disguise [<disguise> [<attribute> <value> ...]]",
                                 help: "Put on a disguise you have what it takes for. Alone: what you're wearing, and what you could.") do |ctx|
            need!(ctx)
            disguise(ctx)
          end

          r.register("undisguise", category: "character", usage: "undisguise [<disguise>]",
                                   help: "Take off a disguise (a mask or helmet comes off with the item: 'remove' it).") do |ctx|
            need!(ctx)
            gone = sys(ctx).remove_disguise(ctx.actor, ctx.args.empty? ? nil : (sys(ctx).defs.find(:disguise, ctx.args)&.id || ctx.args), by: ctx.actor)
            worn = sys(ctx).disguises(ctx.actor).select { |i| i[:src] == "item" }
            ctx.fail!(worn.empty? ? "You aren't disguised." : "Your disguise is something you wear: remove #{worn.first[:item].name}.") if gone.empty?
            ctx.reply("You take off your #{gone.map { |id| sys(ctx).defs.disguise(id)&.name&.downcase || id }.join(' and ')}.")
          end
        end

        # -- appearance -----------------------------------------------------------------------------

        def appearance(ctx)
          s = sys(ctx)
          me = ctx.actor
          words = ctx.argv
          if words.first&.downcase == "for"
            ctx.require!("build")
            ctx.fail!("Usage: appearance for <someone> <command>") if words.size < 3
            target = staff_target(ctx, words[1])
            return staff(ctx, target, words[2].downcase, ctx.rest(3))
          end
          case words.first&.downcase
          when nil then ctx.reply(summary(ctx, me, me))
          when "set"
            ctx.require_args!(3)
            set(ctx, me, words[1], ctx.rest(2))
          when "options" then ctx.reply(options(ctx, me, words[1] || ctx.usage!))
          when "done", "finish"
            s.lock!(me)
            ctx.reply("Your appearance is settled. (From now on it changes the way things change in the world.)")
          when "open", "close"
            item = ctx.find_target(ctx.rest(1), where: %i[inventory]) or ctx.fail!("You aren't wearing that.")
            look = s.item_look(item)
            ctx.fail!("#{item.name.capitalize} can't be opened or closed.") unless look["closable"]
            s.set_item_look(item, "closed", words.first.downcase == "close", by: me)
            ctx.reply("You #{words.first.downcase} #{item.name}.")
            ctx.room&.broadcast("#{me.pn} #{words.first.downcase}s #{item.name}.", except: me) if Gear::ItemData.worn?(item)
          when "services"
            list = s.services_here(me)
            next_list = list.map do |npc, d|
              cost = d["cost"] ? ctx.engine.economy.fmt(d["cost"]["currency"], d["cost"]["amount"].to_i) : "free"
              "  #{d.name.ljust(22)} #{cost.ljust(14)} from #{npc.pn}#{d['choose'] ? "  (choose: #{s.choices_for(d, s.base_template(me) || { 'attrs' => {} }).first(8).join(', ')})" : ''}"
            end
            ctx.fail!("Nobody here offers to change how you look.") if next_list.empty?
            ctx.reply("{bwhite}On offer here:{x}\n#{next_list.join("\n")}\nUse 'appearance order <service> [choice]'.")
          when "order"
            ctx.require_args!(2)
            order(ctx, words[1], ctx.rest(2))
          when "preview"
            ctx.require!("build")
            preview(ctx, ctx.rest(1))
          else
            ctx.reply(options(ctx, me, words.first))
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def staff_target(ctx, word, modify: true)
          t = ctx.find_target(word, where: %i[room]) || ctx.world.character(word.to_s.capitalize) ||
              ctx.world.players.find { |c| c.name.downcase == word.to_s.downcase }
          ctx.fail!("Nobody here or online called #{word}.") unless t
          ctx.fail!("Changing a player's appearance takes the admin role.") if modify && t.is_a?(Character) && !t.equal?(ctx.actor) && !ctx.can?("admin")
          # (an NPC: its area's builders; a player's companion or mount: admins)
          StaffAccess.entity!(ctx, t, t.name) if modify && !t.is_a?(Character)
          t
        end

        def staff(ctx, target, verb, rest)
          s = sys(ctx)
          case verb
          when "set"
            attr, value = rest.split(/\s+/, 2)
            ctx.fail!("Usage: appearance for <someone> set <attribute> <value>") unless attr && value
            set(ctx, target, attr, value)
          when "show" then ctx.reply(summary(ctx, target, ctx.actor, staff: true)) # (read only)
          when "template"
            id = s.set_template(target, rest, by: ctx.actor)
            Log.audit("APPEARANCE #{ctx.actor.name} set template #{id} of #{target.name} (#{target.id})")
            ctx.reply("#{target.name} now uses the #{id} template.")
          when "transform"
            id, secs = rest.split(/\s+/, 2)
            inst = s.transform(target, id.to_s, duration: secs&.to_f, source: "admin", by: ctx.actor)
            Log.audit("APPEARANCE #{ctx.actor.name} transformed #{target.name} (#{target.id}) into #{id}#{secs ? " for #{secs}s" : ''}")
            ctx.reply("#{target.name} is transformed (#{inst ? id : 'no change'}).")
          when "untransform"
            gone = s.untransform(target, rest.empty? ? nil : rest, by: ctx.actor)
            Log.audit("APPEARANCE #{ctx.actor.name} ended #{gone.join(',')} on #{target.name} (#{target.id})") unless gone.empty?
            ctx.reply(gone.empty? ? "Nothing to end." : "Ended: #{gone.join(', ')}.")
          when "disguise"
            id, *pairs = rest.split
            s.apply_disguise(target, id.to_s, as: pairs_hash(pairs), by: ctx.actor, source: "admin", force: true)
            ctx.reply("#{target.name} is disguised.")
          when "undisguise"
            ctx.reply("Removed: #{s.remove_disguise(target, rest.empty? ? nil : rest, by: ctx.actor).join(', ').then { |x| x.empty? ? 'nothing' : x }}.")
          when "modify"
            id, choice = rest.split(/\s+/, 2)
            s.modify(target, id.to_s, choice: choice, source: "admin", role: ctx.role, by: ctx.actor)
            Log.audit("APPEARANCE #{ctx.actor.name} applied #{id} to #{target.name} (#{target.id})")
            ctx.reply("Done.")
          when "describe"
            s.set_description(target, rest, by: ctx.actor)
            Log.audit("APPEARANCE #{ctx.actor.name} described #{target.name} (#{target.id})")
            ctx.reply("Description #{rest.strip.empty? ? 'cleared' : 'set'}.")
          when "unlock", "lock"
            s.change(target, quiet: true) { |d| verb == "lock" ? d["locked"] = true : d.delete("locked") }
            Log.audit("APPEARANCE #{ctx.actor.name} #{verb}ed the appearance of #{target.name} (#{target.id})")
            ctx.reply("#{target.name}'s appearance is #{verb}ed.")
          else ctx.fail!("Staff commands: set, show, template, transform, untransform, disguise, undisguise, modify, describe, unlock, lock.")
          end
        end

        def pairs_hash(list)
          list.each_slice(2).to_h { |k, v| [k.to_s, v.to_s] }.reject { |_, v| v.empty? }
        end

        def set(ctx, target, attr, value)
          s = sys(ctx)
          tmpl = s.base_template(target) or ctx.fail!("There is no appearance template for #{target.equal?(ctx.actor) ? 'you' : target.name}.")
          aid = resolve_attr(ctx, tmpl, attr, value)
          spec = tmpl["attrs"][aid]
          value = value.to_s.strip
          if spec["type"] == "marks"
            have = Array(s.base_attrs(target, tmpl)[aid])
            if (m = value.match(/\Aadd\s+(.+?)(?:\s+on\s+([a-z_ ]+))?\z/i))
              value = have + [{ "text" => m[1], "part" => m[2]&.strip&.tr(' ', '_') }.compact]
            elsif (m = value.match(/\Aremove\s+(\d+)\z/i))
              i = m[1].to_i
              ctx.fail!("There is no #{i}.") unless i.between?(1, have.size)
              value = have.dup.tap { |l| l.delete_at(i - 1) }
            elsif value.match?(/\A(?:clear|none)\z/i)
              value = []
            else
              ctx.fail!("Usage: appearance set #{aid} add <text> [on <part>] | remove <n> | clear")
            end
          elsif value.match?(/\A(?:clear|none|-)\z/i) && !spec["required"]
            value = nil
          end
          s.set_attributes(ctx.actor, target, { aid => value }, role: ctx.role)
          v = s.base_attrs(target, tmpl)[aid]
          shown = spec["type"] == "marks" ? "#{Array(v).size} #{spec['name']&.downcase || aid}" : (s.label(spec, v) || "nothing")
          ctx.reply("#{target.equal?(ctx.actor) ? 'Your' : "#{target.name}'s"} #{(spec['name'] || aid.tr('_', ' ')).downcase}: #{shown}.")
        end

        # An attribute by id, name or prefix; a prefix several share ("hair")
        # goes to the one that takes the value given ("silver": the colour).
        def resolve_attr(ctx, tmpl, word, value = nil)
          w = word.to_s.downcase.tr(" ", "_")
          return w if tmpl["attrs"].key?(w)

          exact = tmpl["attrs"].find { |_, spec| (spec["name"] || "").downcase.tr(" ", "_") == w }
          return exact[0] if exact

          cands = tmpl["attrs"].select { |aid, spec| aid.start_with?(w) || (spec["name"] || "").downcase.tr(" ", "_").start_with?(w) }.keys
          ctx.fail!("There is no '#{word}' to set (see 'appearance').") if cands.empty?
          return cands.first if cands.size == 1 || value.nil?

          fits = cands.select do |aid|
            sys(ctx).coerce(tmpl["attrs"][aid], aid, value)
            true
          rescue ValidationError
            false
          end
          ctx.fail!("Which one: #{cands.map { |c| c.tr('_', ' ') }.join(', ')}?") if fits.size != 1
          fits.first
        end

        def options(ctx, target, word)
          s = sys(ctx)
          tmpl = s.base_template(target) or ctx.fail!("There is no appearance template for you.")
          aid = resolve_attr(ctx, tmpl, word)
          spec = tmpl["attrs"][aid]
          lines = ["{bwhite}#{spec['name'] || aid.tr('_', ' ').capitalize}{x}#{spec['description'] ? " - #{spec['description']}" : ''}"]
          lines << "Now: #{s.label(spec, s.base_attrs(target, tmpl)[aid]) || 'not set'}" unless spec["type"] == "marks"
          case spec["type"]
          when "choice" then lines << "Choices: #{spec['options'].map { |o| o['label'] || o['value'] }.join(', ')}"
          when "number" then lines << "A number#{spec['unit'] ? " in #{spec['unit']}" : ''}#{spec['min'] ? " from #{s.fmt_num(spec['min'])}" : ''}#{spec['max'] ? " to #{s.fmt_num(spec['max'])}" : ''}"
          when "marks"
            Array(s.base_attrs(target, tmpl)[aid]).each_with_index { |m, i| lines << "  #{i + 1}. #{m['text']}#{m['part'] ? " (#{m['part'].tr('_', ' ')})" : ''}" }
            lines << "Add or remove with 'appearance set #{aid} add <text> [on <part>]' or 'remove <n>'."
          else lines << "Free text, at most #{(spec['max_length'] || 60).to_i} characters."
          end
          lines << "Who can change it: #{editable_words(spec['editable'])}."
          lines.join("\n")
        end

        def editable_words(e)
          { "player" => "you, any time", "creation" => "you, while creating your character", "staff" => "staff", "none" => "nobody" }[e] || e
        end

        def summary(ctx, target, viewer, staff: false)
          s = sys(ctx)
          tmpl = s.base_template(target)
          lines = []
          lines << "{bwhite}Your appearance{x}#{tmpl ? " (#{tmpl['name'] || tmpl['id']})" : ''}" unless staff
          lines << "{bwhite}#{target.name}{x} (#{tmpl ? tmpl['name'] || tmpl['id'] : 'no template'})" if staff
          lines << "Others see: #{Appearance::Grammar.with_article(s.short(target))}."
          if tmpl
            attrs = s.base_attrs(target, tmpl)
            rows = tmpl["attrs"].map do |aid, spec|
              v = attrs[aid]
              shown = spec["type"] == "marks" ? Array(v).map { |m| m["text"] }.join("; ") : s.label(spec, v)
              [spec["name"] || aid.tr("_", " ").capitalize, shown.to_s.empty? ? "-" : shown, s.may_edit?(viewer, target, spec, ctx.role) ? "yes" : ""]
            end
            lines << Views.table(rows, %w[Attribute Value Changeable])
          end
          look = s.cached_look(target)
          lines << "Disguised: #{look.disguises.map { |i| i[:def].name }.join(', ')}." unless look.disguises.empty?
          lines << "Transformed: #{look.transforms.map { |_, d| d.name }.join(', ')}." unless look.transforms.empty?
          lines << "Your character is still being created: set what you like, then 'appearance done'." if !staff && s.unlocked?(target)
          lines.join("\n")
        end

        def order(ctx, word, choice)
          s = sys(ctx)
          offers = s.services_here(ctx.actor)
          w = word.downcase
          npc, d = offers.find { |_, x| x.id == w || x.name.downcase == w } || offers.find { |_, x| x.id.start_with?(w) || x.name.downcase.start_with?(w) }
          ctx.fail!("Nobody here offers that (see 'appearance services').") unless d
          part = nil
          if (m = choice.match(/\A(.*?)\s+on\s+([a-z_ ]+)\z/i)) && d["add_mark"]
            choice = m[1]
            part = m[2].strip.tr(" ", "_")
          end
          s.modify(ctx.actor, d.id, choice: choice.empty? ? nil : choice, payer: ctx.actor, provider: npc, source: "service",
                                    role: ctx.role, by: ctx.actor, mark_part: part)
          ctx.reply("#{npc.pn} sees to it: #{d.name.downcase}.") unless d["message"]
        end

        def preview(ctx, rest)
          s = sys(ctx)
          m = rest.match(/\A(.+?)(?:\s+as\s+(.+))?\z/) or ctx.fail!("Usage: appearance preview <someone> [as <observer>]")
          target = ctx.find_target(m[1]) || staff_target(ctx, m[1], modify: false)
          observer = m[2] ? staff_target(ctx, m[2], modify: false) : nil
          text = s.describe(target, observer, detail: :examine) || "(#{observer.name} can't see them at all.)"
          head = observer ? "As #{observer.name} sees #{target.name} (#{s.perception(observer, target)}):" : "#{target.name}, as a stranger sees them:"
          short = observer ? s.display_name(target, observer) : Appearance::Grammar.with_article(s.short(target))
          ctx.reply("{dim}#{head}{x}\nShort: #{short}\n#{text}")
        end

        # -- describe ---------------------------------------------------------------------------------

        def describe(ctx)
          s = sys(ctx)
          me = ctx.actor
          words = ctx.argv
          case words.first&.downcase
          when nil
            d = s.data_of(me)
            ctx.reply("Your description (#{s.mode_of(me)}):\n#{d['d'] || '(none written)'}\nShort: #{d['sd'] || '(generated)'}\n" \
                      "Use 'describe self' to see what others see.")
          when "self" then ctx.reply(s.describe(me, me, detail: :examine))
          when "clear"
            s.set_description(me, nil, by: me)
            s.set_description(me, nil, by: me, short: true)
            ctx.reply("Your written description is cleared.")
          when "short"
            ctx.fail!("Custom descriptions are not allowed here.") unless s.policy("custom_descriptions")
            s.set_description(me, ctx.rest(1), by: me, short: true)
            ctx.reply(ctx.rest(1).strip.empty? ? "Your short description is generated again." : "Short description set.")
          when "mode"
            s.set_mode(me, words[1].to_s.downcase, by: me)
            ctx.reply("Description mode: #{words[1].downcase}.")
          else
            ctx.fail!("Custom descriptions are not allowed here.") unless s.policy("custom_descriptions")
            s.set_description(me, ctx.args, by: me)
            ctx.reply("Description set. ('describe self' shows what others see.)")
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def visible(ctx)
          s = sys(ctx)
          me = ctx.actor
          cov = s.cached_coverage(me)
          lines = ["{bwhite}As others see you:{x} #{Appearance::Grammar.with_article(s.short(me))}"]
          lines << s.describe(me, me).to_s.sub(/\A.*\n/, "")
          hidden = cov.items.reject(&:visible).map { |w| w.item.name }
          lines << "Hidden from view: #{Appearance::Grammar.list(hidden)}." unless hidden.empty?
          p = s.persona(me)
          lines << "{yellow}Your disguise hides who you are#{p.kind == 'cover' ? ' (your face is covered)' : ''}.{x}" if p.instance
          lines << "{dim}You are invisible.{x}" if me.flag?("invisible")
          lines << "{dim}You are hidden.{x}" if me.flag?("hidden")
          ctx.reply(lines.join("\n"))
        end

        # -- introductions and disguises -----------------------------------------------------------------

        def introduce(ctx)
          s = sys(ctx)
          m = ctx.args.match(/\A(?:self|me|myself)(?:\s+as\s+(.+?))?(?:\s+to\s+(.+))?\z/i) or ctx.usage!
          as = m[1]
          to = if m[2]
                 t = ctx.find_target(m[2], where: %i[room]) or ctx.fail!("You don't see them here.")
                 ctx.fail!("That isn't someone you can introduce yourself to.") unless t.is_a?(Actor) && !t.equal?(ctx.actor)
                 [t]
               else
                 ctx.room.actors.reject { |a| a.equal?(ctx.actor) || !s.perceives?(a, ctx.actor) }
               end
          if s.policy("recognition") == "names" && s.persona(ctx.actor).instance.nil? && as.nil?
            ctx.fail!("Everyone here already goes by their names.")
          end
          name = s.introduce(ctx.actor, to, as: as)
          ctx.reply("You introduce yourself#{to.size == 1 ? " to #{to.first.pn}" : ''} as #{name}.")
          to.each { |o| o.send_text("#{ctx.actor.pn} introduces themselves as #{name}.") }
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def disguise(ctx)
          s = sys(ctx)
          me = ctx.actor
          if ctx.args.empty?
            look = s.cached_look(me)
            lines = []
            lines << (look.disguises.empty? ? "You aren't disguised." : "Disguised: #{look.disguises.map { |i| i[:def].name }.join(', ')}.")
            avail = s.defs.all(:disguise).values.select do |d|
              ok, = Gear::Conditions.check(ctx.engine, me, d["requires"])
              ok && (d["item"].nil? || me.items.any? { |i| i.proto_id == d["item"] })
            end
            lines << "You could use: #{avail.map { |d| d.name.downcase }.join(', ')}." unless avail.empty?
            return ctx.reply(lines.join("\n"))
          end
          id, *pairs = ctx.argv
          d = s.defs.find(:disguise, id) or ctx.fail!("There is no such disguise.")
          witnesses = s.witnesses(me)
          before = witnesses.to_h { |w| [w, s.display_name(me, w)] } # (named as they were seen before the change)
          s.apply_disguise(me, d.id, as: pairs.empty? ? nil : pairs_hash(pairs), by: me)
          ctx.reply("You put on your #{d.name.downcase}.")
          before.each { |w, name| w.send_text("#{Appearance::Grammar.cap(name)} changes how #{s.cached_look(me).pronoun['he']} look#{s.cached_look(me).pronoun['plural'] ? '' : 's'}.") } unless d["kind"] == "voice"
        rescue ValidationError => e
          ctx.fail!(e.message)
        end
      end
    end
  end
end
