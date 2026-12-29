# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # 0.9.0: interactive objects, furniture, resources (players) and
      # inspection tools for autonomous NPCs, mechanisms, shops and the
      # environmental simulation (builders).
      module Interaction
        VERBS = %w[pull push turn press use].freeze
        GROUND = /\A(?:(?:the )?(?:ground|floor|dirt|sand|grass)|down|here)\z/i

        module_function

        def register(r)
          opts = { category: "objects" }
          VERBS.each do |verb|
            r.register(verb, **opts, usage: "#{verb} <object>", help: "#{verb.capitalize} a lever, switch or other mechanism.") do |ctx|
              ctx.require_args!
              operate(ctx, find_thing(ctx, ctx.args), verb)
            end
          end
          r.register("operate", **opts, usage: "operate <object> <action>",
                                help: "Work a mechanism with any action it supports (operate winch raise).") do |ctx|
            ctx.require_args!(2)
            words = ctx.argv
            operate(ctx, find_thing(ctx, words[0...-1].join(" ")), words.last.downcase)
          end
          # (1.0.33) alone, or "on the ground": where one is
          { "sit" => ["You sit down.", "sits down"], "rest" => ["You settle down to rest.", "settles down to rest"],
            "sleep" => ["You lie down and go to sleep.", "lies down and goes to sleep"] }.each do |pos, (mine, theirs)|
            r.register(pos, **opts, usage: "#{pos} [on <furniture>]", help: "#{pos.capitalize} on the ground, or on a bench, bed, chair, ... You recover faster.") do |ctx|
              name = ctx.args.to_s.strip.sub(/\A(on|in)\s+/i, "")
              # (what is here to lie on, before the ground)
              near = name.empty? ? ctx.room.items.find { |x| sys(ctx).free_for?(x, pos, ctx.actor) } : nil
              if near.nil? && (name.empty? || name.match?(GROUND))
                sys(ctx).use_ground(ctx.actor, pos)
                ctx.reply("#{mine} {dim}('#{pos == 'sleep' ? 'wake' : 'stand'}' gets you up.){x}")
                ctx.room.broadcast("#{ctx.actor.pn} #{theirs}.", except: ctx.actor)
              else
                item = near || find_thing(ctx, name)
                sys(ctx).use_furniture(ctx.actor, item, pos)
                ctx.reply("You #{pos} on #{item.name}.")
                ctx.room.broadcast("#{ctx.actor.pn} #{pos}s on #{item.name}.", except: ctx.actor)
              end
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
          end
          r.register("stand", aliases: %w[wake], **opts, help: "Get up again.") do |ctx|
            was = sys(ctx).stand(ctx.actor) or ctx.fail!("You are already standing.")
            ctx.reply(was[1] == "sleep" ? "You wake and stand up." : "You stand up.")
            ctx.room.broadcast("#{ctx.actor.pn} stands up.", except: ctx.actor)
          end
          r.register("repair", aliases: %w[rebuild], **opts, usage: "repair <object>",
                               help: "Repair something broken, or rebuild a structure from its remains.") do |ctx|
            ctx.require_args!
            item = find_thing(ctx, ctx.args)
            g = ctx.engine.gear
            if g.enabled? && g.gear?(item) && g.view(item).max_durability && !item["rebuild"].is_a?(Hash)
              shop = ctx.engine.gameplay&.commerce&.shop_in(ctx.room)&.first
              shop = nil unless shop&.[]("repairs")
              pts, paid = g.repair(ctx.actor, item, shop: shop)
              ctx.reply(shop ? "#{item.name} is repaired for #{paid} (#{pts.round(1)} points)." : "You repair #{item.name} (#{pts.round(1)} points, using #{paid}).")
              next
            end
            fixed = sys(ctx).repair(ctx.actor, item)
            ctx.reply("You repair #{fixed.name}.")
            ctx.room.broadcast("#{ctx.actor.pn} repairs #{fixed.name}.", except: ctx.actor)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          r.register("gather", aliases: %w[harvest], **opts, usage: "gather <resource>",
                               help: "Gather from a resource: a vein, a bush, a tree, ...") do |ctx|
            ctx.require_args!
            node = find_thing(ctx, ctx.args)
            items = sys(ctx).harvest(ctx.actor, node)
            ctx.reply(items.empty? ? "You find nothing." : "You gather #{items.size == 1 ? items.first.name : "#{items.size} x #{items.first.name}"}.")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          builder = { capability: "build", category: "building" }
          r.register("mind", **builder, usage: "mind <npc> [think | memory | relations | knowledge]",
                             help: "Look inside an autonomous NPC: needs, activity, scores, memory, relationships.") do |ctx|
            mind_command(ctx)
          end
          r.register("mech", **builder, usage: "mech <object> [state <s> | damage <n> | repair | signal <channel> <value>]",
                             help: "Inspect or drive a mechanism or resource node.") do |ctx|
            mech_command(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          r.register("shopstate", **builder, usage: "shopstate <shop> [restock]",
                                  help: "Stock, money and prices of a shop with limited stock.") do |ctx|
            shop_command(ctx)
          end
          r.register("envcond", **builder, usage: "envcond <scope> <name> <intensity 1-100> [seconds] | envcond <scope> <name> clear",
                                help: "Set a condition with an intensity (simulated if a condition_type exists).") do |ctx|
            ctx.require_args!(3)
            scope, name, val = ctx.argv
            StaffAccess.scope!(ctx, scope)
            if val.casecmp?("clear")
              ok = ctx.engine.environment.clear_condition(scope, name.downcase)
              next ctx.reply(ok ? "Cleared." : "No such condition.")
            end
            v = Float(val, exception: false) or ctx.usage!
            begin
              ctx.engine.environment.set_condition(scope, name.downcase, v.clamp(1, 100).round(1),
                                                   seconds: ctx.argv[3] && ctx.argv[3].to_f)
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            sim = ctx.engine.dynamics.type(name.downcase) ? " (simulated)" : ""
            ctx.reply("#{name.downcase} at #{v.clamp(1, 100)} on #{scope}#{sim}.")
          end
          r.register("simstat", **builder, help: "Autonomous NPCs, interactions, economy and environmental simulation at a glance.") do |ctx|
            e = ctx.engine
            rows = []
            rows << ["ai", e.brain ? e.brain.stats.map { |k, v| "#{k}=#{v}" }.join(" ") : "off"]
            rows << ["routines", e.routines.counts.map { |k, v| "#{k}=#{v}" }.join(" ")]
            rows << ["interactions", e.interactions.stats.map { |k, v| "#{k}=#{v}" }.join(" ")]
            rows << ["dynamics", e.dynamics.stats.map { |k, v| "#{k}=#{v}" }.join(" ")]
            rows << ["economy", e.gameplay ? e.gameplay.economy.stats.map { |k, v| "#{k}=#{v}" }.join(" ") : "off"]
            ctx.reply(Views.table(rows, %w[system state]))
          end
        end

        def sys(ctx) = ctx.engine.interactions

        def find_thing(ctx, spec)
          Targeting.find(ctx.room.items + ctx.actor.items, spec.to_s.strip) or ctx.fail!("You don't see that here.")
        end

        def operate(ctx, item, verb)
          ctx.reply(sys(ctx).operate(ctx.actor, item, verb))
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def mind_command(ctx)
          ctx.require_args!
          brain = ctx.engine.brain or ctx.fail!("Autonomous NPCs are off (ai.enabled).")
          npc = Targeting.find(ctx.room.actors.grep(Mobile), ctx.arg(0)) || ctx.world.find(ctx.arg(0))
          ctx.fail!("No such NPC here.") unless npc.is_a?(Mobile)
          StaffAccess.entity!(ctx, npc, npc.name)
          mind = brain.mind(npc) or ctx.fail!("#{npc.name} has no mind (medit <proto> set mind {...}).")
          case ctx.arg(1)&.downcase
          when "think"
            brain.poke(npc, 0)
            ctx.reply("#{npc.name} will reconsider at the next tick.")
          when "memory"
            rows = mind.recall.sort_by { |m| -m["t"].to_f }.map { |m| [m["k"], m["s"], m["r"], m["v"], Time.at(m["t"].to_f).utc.strftime("%H:%M:%S")] }
            ctx.reply(rows.empty? ? "No memories." : Views.table(rows, %w[kind subject room salience at]))
          when "relations"
            rows = mind.state["rel"].sort_by { |_, r| -r["f"].to_i }.map { |id, r| [id, r["a"], r["f"]] }
            ctx.reply(rows.empty? ? "Knows nobody." : Views.table(rows, %w[who affinity familiarity]))
          when "knowledge"
            rows = mind.state["know"].sort.map { |k, v| [k, v["r"]] }
            ctx.reply(rows.empty? ? "Knows nothing." : Views.table(rows, %w[fact room]))
          else
            x = brain.explain(npc)
            ctx.reply(["{bwhite}#{npc.name}{x} (#{npc.id}) in #{npc.room&.id}#{x['low_detail'] ? ' [low detail]' : ''}",
                       "activity: #{x['activity'].inspect}  next decision in #{x['due_in'].inspect}s",
                       "needs:    #{x['needs'].map { |k, v| "#{k} #{v}" }.join(', ')}",
                       "traits:   #{(AI::BUILTIN_TRAITS | mind.spec.fetch('traits', {}).keys).map { |t| "#{t} #{mind.trait(t).round(2)}" }.join(', ')}",
                       "options:  #{x['scores'].map { |k, v| "#{k} #{v}" }.join(', ')}",
                       "memory #{mind.state['mem'].size}, relations #{mind.state['rel'].size}, knowledge #{mind.state['know'].size} " \
                       "(mind <npc> memory | relations | knowledge)"].join("\n"))
          end
        end

        def mech_command(ctx)
          ctx.require_args!
          s = sys(ctx)
          item = Targeting.find(ctx.room.items + ctx.actor.items, ctx.arg(0)) || ctx.world.find(ctx.arg(0))
          ctx.fail!("No such object.") unless item.is_a?(Item)
          StaffAccess.entity!(ctx, item, item.name)
          case ctx.arg(1)&.downcase
          when "state"
            spec = s.mech_spec(item) or ctx.fail!("Not a mechanism.")
            ctx.fail!("States: #{spec['states'].join(', ')}") unless spec["states"].include?(ctx.arg(2).to_s)
            s.set_state(item, ctx.arg(2), actor: ctx.actor)
            ctx.reply("#{item.name} is now #{s.state_of(item)}.")
          when "damage"
            r = s.damage(item, ctx.arg(2).to_i, actor: ctx.actor)
            ctx.reply(r["debris"] ? "Destroyed; debris #{r['debris']} left behind." : "State: #{r.inspect}")
          when "repair"
            st = s.mech_state(item) or ctx.fail!("Not a mechanism.")
            s.write_state(item, st.merge("hp" => s.mech_spec(item)["durability"], "broken" => nil))
            ctx.reply("Repaired.")
          when "signal"
            s.run_effect(item, { "signal" => ctx.arg(2).to_s, "value" => ctx.arg(3).to_s }, ctx.actor, 0)
            ctx.reply("Signal sent.")
          else
            lines = []
            lines << "mechanism: #{s.mech_state(item).inspect} verbs: #{s.verbs(item).join(', ')}" if s.mech_spec(item)
            lines << "furniture: used by #{s.users_of(item).map(&:name).join(', ').then { |u| u.empty? ? 'nobody' : u }}" if s.furniture(item)
            if (r = s.res_spec(item))
              lines << "resource: #{s.quantity(item)}/#{r['max']} of #{r['yields']}#{r['regen'] ? ", +#{r['regen']['amount']} every #{r['regen']['every']}s" : ''}"
            end
            lines << "rebuild: #{item['rebuild'].inspect}" if item["rebuild"]
            ctx.reply(lines.empty? ? "#{item.name} is an ordinary object." : lines.join("\n"))
          end
        end

        def shop_command(ctx)
          ctx.require_args!
          gp = ctx.engine.gameplay or ctx.fail!("Gameplay is off.")
          shop = gp.index.get("shop", ctx.arg(0)) or ctx.fail!("No shop '#{ctx.arg(0)}'.")
          StaffAccess.shop!(ctx, shop)
          eco = gp.economy
          ctx.fail!("#{shop.name} has unlimited stock and money.") unless eco.tracked?(shop)
          if ctx.arg(1)&.casecmp?("restock")
            eco.restock(shop)
            next_line = "Restocked. "
          end
          st = eco.state(shop)
          rows = Array(shop["sells"]).map do |ref|
            p = ctx.world.prototype(ref)
            [ref, eco.stock(shop, ref) || "unlimited", eco.limited?(shop) ? eco.max_stock(shop, ref) : "-",
             p ? gp.commerce.buy_price(shop, p, ctx.actor) : "?", eco.supply_factor(shop, ref).round(2)]
          end
          money = eco.wallet(shop)
          ctx.reply("#{next_line}#{shop.name}: wallet #{money ? ctx.engine.economy.fmt(shop['currency'], money) : 'unlimited'}, spent #{st['spent']}#{shop['budget'] ? "/#{shop['budget']}" : ''}\n" +
                    Views.table(rows, %w[item stock max price supply]))
        end
      end
    end
  end
end
