# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Shops, reputation and quests (see Gameplay). Registered only when
      # world.gameplay is on. Content packs can replace any of these with
      # `command "buy", override: true do ... end`.
      module GameplayCommands
        module_function

        def register(r)
          opts = { category: "gameplay" }

          # -- shops -------------------------------------------------------------
          r.register("list", **opts, help: "See what the shop here sells.") do |ctx|
            shop, keeper = shop!(ctx)
            c = commerce(ctx)
            offers = c.offers(shop, ctx.actor)
            limited = offers.any?(&:stock)
            rows = offers.each_with_index.map do |o, i|
              [i + 1, o.proto.name, "#{o.price} #{c.currency(shop)}", *(limited ? [o.stock] : [])]
            end
            head = "{bwhite}#{shop.name}{x}#{keeper ? " (#{keeper.name})" : ''}"
            buys = Array(shop["buys"]).empty? ? "It buys nothing." : "It also buys things (sell <item>, value <item>)."
            ctx.reply(rows.empty? ? "#{head}\nNothing for sale. #{buys}" : "#{head}\n#{Views.table(rows, limited ? %w[# item price stock] : %w[# item price])}\n#{buys}")
          end

          r.register("buy", **opts, usage: "buy <item | number> [quantity]", help: "Buy from the shop here.") do |ctx|
            ctx.require_args!
            shop, keeper = shop!(ctx)
            words = ctx.argv.dup
            qty = 1
            # "buy bread 3" or "buy 3 bread"; a lone number is a list position.
            if words.size > 1 && words.last.match?(/\A\d+\z/)
              qty = words.pop.to_i
            elsif words.size > 1 && words.first.match?(/\A\d+\z/)
              qty = words.shift.to_i
            end
            offer = find_offer(ctx, shop, words.join(" ")) or ctx.fail!("#{shop.name} doesn't sell that. (list)")
            items, total = commerce(ctx).buy(ctx.actor, shop, offer, qty, keeper: keeper)
            cur = commerce(ctx).currency(shop)
            what = items.size == 1 ? items.first.name : "#{items.size} x #{offer.proto.name}"
            ctx.reply("You buy #{what} for #{total} #{cur}. (#{ctx.actor.balance(cur)} left)")
            ctx.room.broadcast("#{ctx.actor.name} buys #{what}.", except: ctx.actor)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("sell", **opts, usage: "sell <item>", help: "Sell something you carry to the shop here.") do |ctx|
            ctx.require_args!
            shop, keeper = shop!(ctx)
            item = Targeting.find(ctx.actor.items, ctx.args) or ctx.fail!("You aren't carrying that.")
            name = item.name
            price = commerce(ctx).sell(ctx.actor, shop, item, keeper: keeper)
            cur = commerce(ctx).currency(shop)
            ctx.reply("You sell #{name} for #{price} #{cur}. (#{ctx.actor.balance(cur)} now)")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("value", **opts, usage: "value <item>", help: "Ask what the shop here would pay for something.") do |ctx|
            ctx.require_args!
            shop, = shop!(ctx)
            item = Targeting.find(ctx.actor.items, ctx.args) or ctx.fail!("You aren't carrying that.")
            price = commerce(ctx).sell_price(shop, item, ctx.actor)
            ctx.reply(price ? "#{shop.name} would pay #{price} #{commerce(ctx).currency(shop)} for #{item.name}." :
                              "#{shop.name} doesn't buy #{item.name}.")
          end

          r.register("balance", aliases: %w[money], **opts, help: "Show the money you carry.") do |ctx|
            w = ctx.actor.wallet
            ctx.reply(w.empty? ? "You have no money." : "You have #{w.sort.map { |c, n| "#{n} #{c}" }.join(', ')}.")
          end

          # -- reputation --------------------------------------------------------------
          r.register("reputation", aliases: %w[factions], **opts, help: "Your standing with factions.") do |ctx|
            f = ctx.engine.gameplay.factions
            known = f.all.to_h { |e| [e.id, e] }
            ids = (ctx.actor.reputation.keys | known.keys).sort
            rows = ids.filter_map do |id|
              s = ctx.actor.standing(id)
              e = known[id]
              next if s.zero? && e.nil?

              [e&.name || id, s, (e && f.rank(e, s)) || "-"]
            end
            ctx.reply(rows.empty? ? "You are unknown to every faction." : Views.table(rows, %w[faction standing rank]))
          end

          # -- quests -----------------------------------------------------------------
          r.register("quest", aliases: %w[quests], **opts, usage: "quest [list | info <quest> | accept <quest> | " \
                                                                "complete <quest> | abandon <quest>]",
                                       help: "Your quests, and those offered by people here.") do |ctx|
            quest_command(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("talk", **opts, usage: "talk <someone>", help: "Talk to someone: greetings and quests.") do |ctx|
            ctx.require_args!
            npc = Targeting.find(ctx.room.actors.reject { |a| a.equal?(ctx.actor) }, ctx.args) or ctx.fail!("They aren't here.")
            ctx.fail!("#{npc.name} is a player; just say something.") if npc.is_a?(Character)
            # A branching dialogue takes over when the NPC has one.
            if ctx.session && (lines_conv = ctx.engine.gameplay.dialogue.start(ctx.actor, npc))
              lines, conv = lines_conv
              ctx.reply(lines.join("\n"))
              ctx.session.push_handler(Session::Handlers::Conversation.new(conv)) if conv
              next
            end
            q = ctx.engine.gameplay.quests
            proto = npc.proto_id && ctx.world.prototype(npc.proto_id)
            lines = []
            greeting = proto&.[]("greeting")
            lines << (greeting ? "#{npc.name} says, '#{greeting}'" : "#{npc.name} has nothing to say.")
            q.note(ctx.actor, "talk", npc.proto_id) if npc.proto_id
            ready = q.active(ctx.actor).select { |quest| quest["giver"] == npc.proto_id }
            ready.each { |quest| lines << "{cyan}#{npc.name} asks about #{quest.name}.{x} (quest complete #{quest.id})" }
            offered = q.offered_by(ctx.actor, npc)
            offered.each { |quest| lines << "{cyan}#{npc.name} offers: #{quest.name}{x} - #{quest['summary'].to_s[0, 120]} (quest accept #{quest.id})" }
            ctx.engine.events.publish(:talked, actor: ctx.actor, npc: npc, room: ctx.room)
            ctx.reply(lines.join("\n"))
          end

          # -- staff ------------------------------------------------------------------
          r.register("grant", capability: "admin", category: "admin", usage: "grant <player> <amount> [currency]",
                              help: "Give (or with a negative amount, take) money from an online player.") do |ctx|
            ctx.require_args!(2)
            target = ctx.world.character(ctx.arg(0)) or ctx.fail!("No such player online.")
            amount = Integer(ctx.arg(1), exception: false) or ctx.usage!
            cur = (ctx.arg(2) || ctx.engine.gameplay.default_currency).downcase
            ctx.fail!("Currencies are identifiers.") unless Attributes::ID.match?(cur)
            begin
              now = target.adjust_balance(cur, amount)
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            Log.audit("GRANT #{amount} #{cur} to #{target.name} by #{ctx.actor.name}")
            ctx.reply("#{target.name} now has #{now} #{cur}.")
          end

          r.register("repset", capability: "admin", category: "admin", usage: "repset <player> <faction> <-1000..1000>",
                               help: "Set a player's standing with a faction.") do |ctx|
            ctx.require_args!(3)
            target = ctx.world.character(ctx.arg(0)) or ctx.fail!("No such player online.")
            faction = ctx.arg(1).downcase
            ctx.fail!("Faction ids are identifiers.") unless Attributes::ID.match?(faction)
            value = Integer(ctx.arg(2), exception: false) or ctx.usage!
            now = ctx.engine.gameplay.factions.set(target, faction, value)
            Log.audit("REPSET #{target.name} #{faction} #{now} by #{ctx.actor.name}")
            ctx.reply("#{target.name}'s standing with #{faction} is now #{now}.")
          end
        end

        def commerce(ctx) = ctx.engine.gameplay.commerce

        def shop!(ctx)
          shop, keeper = commerce(ctx).shop_in(ctx.room)
          ctx.fail!("There is no shop here.") unless shop
          reason = commerce(ctx).refusal(shop, ctx.room, ctx.actor)
          ctx.fail!(reason) if reason
          [shop, keeper]
        end

        def find_offer(ctx, shop, spec)
          offers = commerce(ctx).offers(shop, ctx.actor)
          return offers[spec.to_i - 1] if spec.match?(/\A\d+\z/) && spec.to_i.positive?

          n, word = Targeting.parse(spec)
          return nil if n == :all || word.to_s.empty?

          word = word.downcase
          offers.select do |o|
            o.proto.name.downcase.split.any? { |w| w.start_with?(word) } ||
              Array(o.proto["keywords"]).any? { |k| k.to_s.downcase.start_with?(word) }
          end[n - 1]
        end

        def quest_command(ctx)
          q = ctx.engine.gameplay.quests
          sub = ctx.arg(0)&.downcase || "list"
          spec = ctx.argv.drop(1).join(" ")
          givers = ctx.room.actors.select { |a| a.is_a?(Mobile) }
          case sub
          when "list"
            lines = q.active(ctx.actor).map do |quest|
              st = q.status(ctx.actor, quest)
              "#{quest.name} [#{quest.id}] - #{st.count(&:done)}/#{st.size} done"
            end
            offered = givers.flat_map { |g| q.offered_by(ctx.actor, g).map { |quest| [quest, g] } }
            out = lines.empty? ? ["You have no quests."] : ["{bwhite}Your quests{x}", *lines]
            unless offered.empty?
              out << "{bwhite}Offered here{x}"
              offered.each { |quest, g| out << "#{quest.name} [#{quest.id}] from #{g.name}" }
            end
            done = ctx.actor.quest_log["completed"].size
            out << "Completed: #{done}." if done.positive?
            ctx.reply(out.join("\n"))
          when "info"
            quest = find_quest(ctx, spec, q.active(ctx.actor) + givers.flat_map { |g| q.offered_by(ctx.actor, g) })
            lines = ["{bwhite}#{quest.name}{x}", quest["summary"].to_s].reject(&:empty?)
            Array(quest["steps"]).each { |s| lines << "  - #{s}" }
            if q.active?(ctx.actor, quest)
              q.status(ctx.actor, quest).each { |s| lines << "  [#{s.done ? 'x' : ' '}] #{q.describe(s.objective, s)}" }
            else
              q.objectives(quest).each { |o| lines << "  [ ] #{q.describe(o)}" }
            end
            lines << "Return to #{q.proto_name(quest['giver'])}." if quest["giver"]
            ctx.reply(lines.join("\n"))
          when "accept"
            candidates = givers.flat_map { |g| q.offered_by(ctx.actor, g) }
            quest = find_quest(ctx, spec, candidates, any_giverless: true)
            giver = quest["giver"] && givers.find { |g| g.proto_id == quest["giver"] }
            q.accept(ctx.actor, quest, giver: giver)
            ctx.reply("{green}Quest accepted: #{quest.name}.{x}#{"\n#{quest['summary']}" if quest['summary']}")
          when "abandon"
            quest = find_quest(ctx, spec, q.active(ctx.actor))
            q.abandon(ctx.actor, quest)
            ctx.reply("You abandon #{quest.name}.")
          when "complete"
            quest = find_quest(ctx, spec, q.active(ctx.actor))
            giver = quest["giver"] && givers.find { |g| g.proto_id == quest["giver"] }
            got = q.complete(ctx.actor, quest, giver: giver)
            ctx.reply("{green}Quest complete: #{quest.name}!{x}#{" You receive #{got.join(', ')}." unless got.empty?}")
          else ctx.usage!
          end
        end

        # A quest by key, id or name among candidates; quests with no giver
        # can also be named directly.
        def find_quest(ctx, spec, candidates, any_giverless: false)
          ctx.fail!("Which quest?") if spec.strip.empty?
          q = ctx.engine.gameplay.quests
          word = spec.strip.downcase
          found = candidates.find { |c| c.key == word || c.id == word } ||
                  candidates.find { |c| c.name.downcase.start_with?(word) } ||
                  candidates.find { |c| c.name.downcase.include?(word) }
          if found.nil? && any_giverless
            direct = q.get(word)
            found = direct if direct && direct["giver"].nil?
          end
          found || ctx.fail!("No such quest#{any_giverless ? ' is offered here' : ''}.")
        end
      end
    end
  end
end
