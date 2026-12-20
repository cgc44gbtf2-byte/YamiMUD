# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Equipment appearance effects (docs/EFFECTS.md): what your equipment
      # shows, how effects are shown to you, cosmetics you have unlocked, and
      # the staff's tools.
      module EffectCommands
        module_function

        def sys(ctx) = ctx.engine.appearance

        def register(r)
          r.register("effects", aliases: %w[cosmetics], category: "equipment",
                                usage: "effects [active | self | <target> | inspect <target> | show|hide|toggle <effect> [on <target>] | " \
                                       "mode full|simple|color|text|off | preview <effect> [on <item>] | " \
                                       "customize <target> <effect> color <c> [<c2>] | style <s> | text <words> | intensity <n> | place <point> | reset | " \
                                       "unlocked | use <effect> on <target> | remove <effect> from <item> | learn <item> | buy <effect>]",
                                help: <<~HELP.strip) { |ctx| effects(ctx) }
                                  The visible effects of equipment, people, mounts, companions and vehicles:
                                  flames, glows, inscriptions, auras, trails. A target is an item you carry,
                                  "self", or someone or something here (yours: your mount, companion, vehicle).
                                    effects                         what is on you (if anything), then what your equipment shows
                                    effects active                  only what is on you: effects, states, injuries (also 'affects')
                                    effects self                    your own effects, where they sit, how strong
                                    effects <target> | inspect <target>   an item's effects and scores; anyone's as you see them
                                    effects hide|show <effect> [on <target>]   hide one of yours from everyone (where allowed)
                                    effects mode full|simple|color|text|off  how effects are shown to you
                                    effects preview <effect> [on <item>]     what it looks like
                                    effects customize <target> <effect> color crimson [gold] | style <style> | text <words> |
                                                      intensity <n> | place <point> | reset
                                    effects unlocked | use <effect> on <target> | remove <effect> from <item>
                                    effects learn <item> | buy <effect>      unlock cosmetics (an item; someone who offers them)
                                  Staff: effects staff apply|remove <effect> on <target> [seconds] | aura <effect> on <someone> <seconds> |
                                         unlock <effect> for <someone> | test <effect> on <target>
                                HELP
        end

        def need!(ctx)
          a = sys(ctx)
          ctx.fail!("Equipment effects are not in use in this game.") unless a&.active? && a.effects_on?
          a
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def item!(ctx, spec, anywhere: false)
          list = ctx.actor.items
          list += ctx.room.contents.grep(Item) if anywhere && ctx.room
          Targeting.find(list, spec.to_s.strip) or ctx.fail!("You aren't carrying #{spec}.")
        end

        def effect!(ctx, word) = sys(ctx).defs.find(:effect, word.to_s) || ctx.fail!("There is no effect #{word}.")

        def effects(ctx)
          words = ctx.argv
          # (1.0.12) the effects on you (combat states, timed effects,
          # injuries): alone, or before your equipment's effects
          return ctx.reply(active_block(ctx) || "No effects are on you.") if words.first&.downcase == "active"

          a = sys(ctx)
          unless a&.active? && a.effects_on?
            return ctx.reply(active_block(ctx) || "No effects are on you.") if words.empty?

            need!(ctx)
          end
          case words.first&.downcase
          when nil
            if (b = active_block(ctx, only_if_any: true))
              ctx.reply(b)
            end
            overview(ctx, a)
          when "self", "me" then entity_view(ctx, a, ctx.actor)
          when "inspect"
            t = target!(ctx, words.drop(1).join(" "))
            t.is_a?(Item) ? inspect(ctx, a, t) : entity_view(ctx, a, t)
          when "hide", "show", "toggle" then hide(ctx, a, words.first.downcase, words.drop(1).join(" "))
          when "mode" then ctx.reply("Effects are now shown to you: #{guarded(ctx) { a.set_fx_mode(ctx.actor, words[1].to_s.downcase) }}.")
          when "preview" then preview(ctx, a, words.drop(1).join(" "))
          when "customize", "custom" then customize(ctx, a, words.drop(1))
          when "unlocked" then unlocked(ctx, a)
          when "use", "select" then use(ctx, a, words.drop(1).join(" "))
          when "remove"
            m = words.drop(1).join(" ").match(/\A(.+?)\s+from\s+(.+)\z/i) or ctx.usage!
            item = item!(ctx, m[2])
            d = effect!(ctx, m[1])
            ctx.fail!("Only cosmetics you put on yourself can be removed.") unless Array(a.item_fx(item)["add"]).include?(d.id) && a.fx_unlocked?(ctx.actor, d.id)
            guarded(ctx) { a.remove_effect(item, d.id) }
            ctx.reply("You take #{d.name} off #{item.name}.")
          when "learn"
            item = item!(ctx, words.drop(1).join(" "))
            got = guarded(ctx) { a.learn_from_item(ctx.actor, item) }
            ctx.reply("You learn #{Appearance::Grammar.list(got.map(&:name))}.")
          when "buy"
            d = guarded(ctx) { a.buy_effect(ctx.actor, words.drop(1).join(" ")) }
            ctx.reply("You can now use #{d.name}.")
          when "staff" then staff(ctx, a, words.drop(1))
          else
            t = target!(ctx, words.join(" "))
            t.is_a?(Item) ? inspect(ctx, a, t) : entity_view(ctx, a, t)
          end
        end

        # An item you carry, yourself ("self", "me"), or someone or
        # something here, as you perceive it (0.25.0).
        def target!(ctx, spec)
          spec = spec.to_s.strip
          ctx.usage! if spec.empty?
          return ctx.actor if %w[self me myself].include?(spec.downcase)

          Targeting.find(ctx.actor.items, spec) || ctx.find_target(spec, where: %i[room]) || ctx.fail!("You see no #{spec} here.")
        end

        # An entity's own effects: all of them, for its owner (you, your
        # mount, companion or vehicle); what you perceive, for anyone else.
        def entity_view(ctx, a, e)
          me = ctx.actor
          own = a.owns?(me, e)
          title = me.equal?(e) ? "You" : Appearance::Grammar.cap(a.display_name(e, me))
          lines = ["{bwhite}#{title}{x}#{own ? '' : ' {dim}(as you see them){x}'}"]
          if own
            list = a.wearer_effects(e).reject(&:item).select { |x| a.sensed?(x.defn, me) }
            whose = me.equal?(e) ? "your" : "their"
            lines << (list.empty? ? "  No effects of #{whose} own." : "  #{whose.capitalize} own:")
            list.each do |x|
              extra = []
              extra << "on #{x.part.tr('_', ' ')}" if x.part
              extra << "intensity #{x.intensity}" if x.intensity.to_i > 1
              extra << "from #{x.sources.map { |s| ANSI.escape(Presentation::Sources.label(ctx.engine, s, entity: e)) }.uniq.join(', ')}"
              lines << "    #{label(a, x)} {dim}(#{extra.join('; ')}){x}"
            end
            sc = a.entity_scores(e).reject { |sid, _| a.defs.score(sid)&.[]("visible") == false }
            sc.each { |sid, i| lines << "  #{a.defs.score(sid)&.name || sid}: #{i['points'].round(2)} points" }
          else
            seen = a.visible_effects(e, me)
            lines << "  Nothing you can make out." if seen.empty?
            seen.each do |x, how|
              t = case how
                  when :sound then a.fx_text(x, "sound", mode: a.fx_mode(me), pronoun: a.look_pronoun(e))
                  when :vague then a.fx_text(x, "vague", mode: a.fx_mode(me), pronoun: a.look_pronoun(e))
                  when :covered then a.fx_text(x, "covered", mode: a.fx_mode(me), pronoun: a.look_pronoun(e))
                  when :concealed then a.fx_text(x, "concealed", mode: a.fx_mode(me), pronoun: a.look_pronoun(e))
                  else a.fx_text(x, "worn", mode: a.fx_mode(me), pronoun: a.look_pronoun(e)) || a.fx_text(x, "text", mode: a.fx_mode(me), pronoun: a.look_pronoun(e))
                  end
              lines << "  #{Appearance::Grammar.cap(t)}" if t
            end
          end
          ctx.reply(ctx.engine.presentation.format_for(ctx.session || me).fit(lines.join("\n")))
        end

        def overview(ctx, a)
          me = ctx.actor
          lines = ["{bwhite}Your equipment's effects{x} (shown to you: #{a.fx_mode(me)})"]
          any = false
          me.items.each do |i|
            list = a.known_item_effects(i, me)
            next if list.empty?

            any = true
            worn = Gear::ItemData.worn?(i) ? "" : " {dim}(carried){x}"
            lines << "  #{i.name}#{worn}: #{list.map { |x| label(a, x) }.join('; ')}"
          end
          own = a.own_effects(me, { wearer: true, env: false }).select { |x| a.sensed?(x.defn, me) }
          own.each { |x| any = true; lines << "  around you: #{label(a, x)}" }
          lines << "  (none)" unless any
          ctx.reply(ctx.engine.presentation.format_for(ctx.session || me).fit(lines.join("\n")))
        end

        def active_block(ctx, only_if_any: false)
          c = ctx.engine.combat
          return nil unless c.respond_to?(:effects_block) && c.enabled? && ctx.actor.is_a?(Character)
          return nil if only_if_any && c.active_effects(c.combatant_of(ctx.actor)).empty?

          c.effects_block(ctx.actor, ctx.engine.presentation.format_for(ctx.session || ctx.actor))
        end

        def label(a, x)
          t = a.fx_text(x, "short", mode: "full") || x.defn.name
          extra = []
          extra << "hidden" if x.hidden
          extra << "#{(x.until - a.wall_now).ceil}s left" if x.until
          "#{x.defn.name}: #{t}#{extra.empty? ? '' : " {dim}(#{extra.join(', ')}){x}"}"
        end

        def inspect(ctx, a, item)
          lines = ["{bwhite}#{item.name}{x}"]
          active = a.known_item_effects(item, ctx.actor)
          all_ids = a.item_effects(item).map(&:id) # (in force, perceived or not: never listed as "not showing")
          lines << (active.empty? ? "No effects show on it." : "Effects:")
          active.each do |x|
            lines << "  #{label(a, x)}"
            t = a.fx_text(x, "detail", mode: a.fx_mode(ctx.actor), pronoun: a.defs.pronoun_set("it")) || a.fx_text(x, "text", mode: a.fx_mode(ctx.actor), pronoun: a.defs.pronoun_set("it"))
            lines << "    #{Appearance::Grammar.cap(t)}" if t
            c = x.defn["customize"]
            lines << "    {dim}customizable: #{[c['colors'] && 'colours', c['styles'] && 'style', c['text'] && 'description'].compact.join(', ')}#{c['fee'] ? " (fee #{c['fee'].map { |k, v| "#{v} #{k}" }.join(', ')})" : ''}{x}" if c
          end
          candidates = a.defs.all(:effect).values.select do |d|
            (d["scope"] || "item") == "item" && !all_ids.include?(d.id) && a.sensed?(d, ctx.actor) &&
              (d["auto"] || a.proto_effects(item).any? { |e| (e.is_a?(Hash) ? e["id"] : e).to_s == d.id } || Array(a.item_fx(item)["add"]).include?(d.id))
          end
          candidates.first(8).each do |d|
            _, why = a.effect_reasons(item, d)
            next if why.include?("for #{Array(d['applies']).join(', ')}")

            lines << "  {dim}#{d.name}: not showing (#{why.join('; ')}){x}"
          end
          v = ctx.engine.gear.gear?(item) ? ctx.engine.gear.view(item) : nil
          a.item_scores(item, v, ctx.engine.gear.carrier_of(item), { wearer: false, env: false }).each do |sid, info|
            s = a.defs.score(sid)
            next if s && s["visible"] == false

            nxt = s && s["thresholds"].keys.map(&:to_f).sort.find { |k| k > info["points"] }
            lines << "  #{s&.name || sid}: #{info['points'].round(2)} points#{nxt ? " (next at #{nxt.round(2)})" : ''}"
          end
          ctx.reply(lines.join("\n"))
        end

        def hide(ctx, a, verb, rest)
          m = rest.match(/\A(.+?)(?:\s+on\s+(.+))?\z/i) or ctx.usage!
          d = effect!(ctx, m[1])
          item = m[2] ? target!(ctx, m[2]) : nil
          item = nil if item.equal?(ctx.actor)
          holder = item.is_a?(Item) ? nil : (item || ctx.actor)
          now_hidden = if item.is_a?(Item) then Array(a.item_fx(item)["hidden"]).include?(d.id)
                       else holder.appearance_data? && Array(holder.appearance_data.dig("fx", "hidden")).include?(d.id)
                       end
          hidden = verb == "hide" || (verb == "toggle" && !now_hidden)
          guarded(ctx) { a.set_hidden(ctx.actor, d.id, hidden, item: item) }
          ctx.reply("#{d.name} is now #{hidden ? 'hidden from others' : 'shown'}#{item ? " on #{item.name}" : ''}.")
        end

        def preview(ctx, a, rest)
          m = rest.match(/\A(.+?)(?:\s+on\s+(.+))?\z/i) or ctx.usage!
          d = effect!(ctx, m[1])
          item = m[2] ? item!(ctx, m[2]) : nil
          x = Appearance::Effects::Active.new(defn: d, item: item, sources: [], custom: item ? (a.item_fx(item)["custom"] || {})[d.id] : nil)
          mode = a.fx_mode(ctx.actor)
          lines = ["{bwhite}#{d.name}{x}#{d['category'] ? " (#{d['category']})" : ''}"]
          lines << d["description"] if d["description"]
          %w[short text worn detail room vague sound covered activate combat].each do |k|
            t = a.fx_text(x, k, mode: mode, pronoun: a.defs.pronoun_set(k == "detail" ? "it" : "they"), owner_ref: "your")
            lines << "  #{k}: #{t}" if t
          end
          lines << "  seen: #{d['visibility'] || a.defs.effect_category(d['category'])&.[]('visibility') || 'transparent'}"
          ctx.reply(lines.join("\n"))
        end

        def customize(ctx, a, words)
          ctx.usage! if words.size < 3
          item = nil
          d = nil
          rest = nil
          (words.size - 2).downto(1) do |k|
            spec = words.first(k).join(" ")
            i = %w[self me].include?(spec.downcase) ? ctx.actor : (Targeting.find(ctx.actor.items, spec) || ctx.find_target(spec, where: %i[room])) or next
            words.drop(k).each_index do |j|
              e = a.defs.find(:effect, words.drop(k).first(j + 1).join(" ")) or next
              item = i
              d = e
              rest = words.drop(k + j + 1)
            end
            break if d
          end
          ctx.fail!("Name an item you carry, yourself or something of yours, and one of its effects.") unless item && d
          what = rest.first&.downcase
          args = rest.drop(1)
          opts = case what
                 when "color", "colour", "colors", "colours" then { colors: args }
                 when "style" then { style: args.join("_") }
                 when "text", "description" then { text: ctx.args.split(/\s(?:text|description)\s/i, 2).last }
                 when "intensity", "strength" then { intensity: args.first.to_i }
                 when "place", "on", "at" then { attach: args.join("_") }
                 when "reset" then { reset: true }
                 else ctx.fail!("Customize its colour, style, text, intensity or place, or reset it.")
                 end
          guarded(ctx) { a.customize_effect(ctx.actor, item, d.id, **opts) }
          whose = item.equal?(ctx.actor) ? "Your" : "#{item.name}'s"
          ctx.reply("#{whose} #{d.name} is #{opts[:reset] ? 'back as it was' : 'changed'}.")
        end

        def unlocked(ctx, a)
          ids = ctx.actor.appearance_data? ? Array(ctx.actor.appearance_data.dig("fx", "unlocked")) : []
          return ctx.reply("You have unlocked no cosmetics.") if ids.empty?

          ctx.reply((["{bwhite}Unlocked cosmetics{x}"] + ids.filter_map { |id| (d = a.defs.effect(id)) && "  #{d.name}: #{a.fx_text(Appearance::Effects::Active.new(defn: d, item: nil, sources: []), 'short') || d['description']}" }).join("\n"))
        end

        def use(ctx, a, rest)
          m = rest.match(/\A(.+?)\s+on\s+(.+)\z/i) or ctx.usage!
          d = effect!(ctx, m[1])
          item = target!(ctx, m[2])
          if item.is_a?(Item)
            guarded(ctx) { a.select_effect(ctx.actor, item, d.id) }
          else
            guarded(ctx) { a.select_entity_effect(ctx.actor, item, d.id) } # (0.25.0: yourself, your mount, companion or vehicle)
          end
          ctx.reply("#{item.equal?(ctx.actor) ? 'You now show' : "#{item.name} now shows"} #{d.name}.")
        end

        # -- staff -----------------------------------------------------------------------------------

        def staff(ctx, a, words)
          ctx.require!("build")
          text = words.join(" ")
          by = ctx.account&.name || ctx.actor.name
          case words.first&.downcase
          when "apply", "remove"
            m = text.match(/\A\w+\s+(.+?)\s+on\s+(.+?)(?:\s+(\d+))?\z/i) or ctx.usage!
            d = effect!(ctx, m[1])
            t = staff_target!(ctx, m[2])
            staff_may!(ctx, t)
            if words.first.casecmp?("apply")
              guarded(ctx) { t.is_a?(Item) ? a.apply_effect(t, d.id, duration: m[3]&.to_f, by: by) : a.apply_entity_effect(t, d.id, duration: m[3]&.to_f, by: by) }
              ctx.reply("#{t.name} shows #{d.name}#{m[3] ? " for #{m[3]}s" : ''}.")
            else
              guarded(ctx) { t.is_a?(Item) ? a.remove_effect(t, d.id, by: by) : a.remove_entity_effect(t, d.id, by: by) }
              ctx.reply("#{d.name} is off #{t.name}.")
            end
          when "aura"
            m = text.match(/\Aaura\s+(.+?)\s+on\s+(.+?)\s+(\d+)\z/i) or ctx.usage!
            d = effect!(ctx, m[1])
            who = staff_target!(ctx, m[2])
            staff_may!(ctx, who)
            guarded(ctx) { a.apply_wearer_effect(who, d.id, duration: m[3].to_f, by: by) }
            ctx.reply("#{who.name} shows #{d.name} for #{m[3]}s.")
          when "unlock"
            m = text.match(/\Aunlock\s+(.+?)\s+for\s+(.+)\z/i) or ctx.usage!
            ctx.require!("admin")
            d = effect!(ctx, m[1])
            who = ctx.world.character(m[2].capitalize) || ctx.find_target(m[2], where: %i[room]) or ctx.fail!("Nobody here or online called #{m[2]}.")
            guarded(ctx) { a.unlock_effect(who, d.id, source: "staff", by: by) }
            Log.audit("EFFECT unlock #{d.id} for #{who.name} by #{by}")
            ctx.reply("#{who.name} can use #{d.name}.")
          when "test"
            m = text.match(/\Atest\s+(.+?)\s+on\s+(.+)\z/i) or ctx.usage!
            d = effect!(ctx, m[1])
            t = staff_target!(ctx, m[2])
            if t.is_a?(Item)
              active, why = a.effect_reasons(t, d)
            else
              active, why = a.entity_effect_reasons(t, d)
            end
            ctx.reply("#{d.name} on #{t.name}: #{active ? 'showing' : "not showing (#{why.join('; ')})"}.")
          else ctx.usage!
          end
        end

        def staff_target!(ctx, spec)
          return ctx.actor if %w[self me].include?(spec.to_s.strip.downcase)

          Targeting.find(ctx.actor.items + (ctx.room ? ctx.room.contents.grep(Item) : []), spec.to_s.strip) ||
            ctx.find_target(spec, where: %i[room]) || ctx.fail!("Nothing here called #{spec}.")
        end

        # Who may change a target's effects (1.0.0): the shared staff rules
        # (StaffAccess, YamiMUD::Ownership), as every builder command: what a
        # player has (themselves, their companions, vehicles, bound items and
        # corpse, anything those hold, on them or on the ground) is admins';
        # anything else, its area's builders. A builder's own self and what
        # they carry stay theirs to dress, as before.
        def staff_may!(ctx, target)
          return if target.equal?(ctx.actor) || StaffAccess.player_of(target).equal?(ctx.actor) && !foreign_stake?(ctx, target)

          StaffAccess.entity!(ctx, target, target.respond_to?(:name) ? target.name : "that")
        end

        # (something a builder carries that is still another player's: bound to them)
        def foreign_stake?(ctx, target)
          return false unless target.is_a?(Item)

          own = target.gear.is_a?(Hash) && target.gear["own"]
          own.is_a?(Hash) && %w[character account].include?(own["mode"].to_s) &&
            ![ctx.actor.id, ctx.actor.name, ctx.actor.account_name, ctx.account&.name].compact.map { |x| x.to_s.downcase }.include?(own["id"].to_s.downcase)
        end
      end
    end
  end
end
