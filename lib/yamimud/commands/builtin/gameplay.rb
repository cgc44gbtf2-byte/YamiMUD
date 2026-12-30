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
            eco = ctx.engine.economy
            cur = c.currency(shop, ctx.room)
            offers = c.offers(shop, ctx.actor)
            limited = offers.any?(&:stock)
            rows = offers.each_with_index.map do |o, i|
              [i + 1, o.item ? "#{c.label(o.item)} (#{condition(ctx, o.item)})" : o.name,
               eco.fmt(cur, o.price), *(limited ? [o.stock || "-"] : [])]
            end
            eco.gmcp(ctx.actor, "Economy.Shop", { "name" => shop.name, "keeper" => keeper&.name, "currency" => cur,
                                                  "items" => offers.each_with_index.map { |o, i| { "n" => i + 1, "name" => o.name, "item" => o.proto.id, "price" => o.price, "price_text" => eco.fmt(cur, o.price), "stock" => o.stock }.compact } })
            head = Views.heading(ctx.actor, shop.name, keeper&.name)
            # (1.0.36) vehicles too: a dealer showed "Nothing for sale"
            cars = vehicle_offers(ctx)
            unless cars.empty?
              table = Views.table(cars.each_with_index.map { |(p, price, _), i| [rows.size + i + 1, p.name, eco.fmt(cur, price)] }, %w[# vehicle price])
              table = "#{Views.table(rows, limited ? %w[# item price stock] : %w[# item price])}\n\n#{table}" unless rows.empty?
              next ctx.reply("#{head}\n#{table}\n'buy #{cars.first[0].name.split.last.downcase}' or its number buys one.")
            end
            buys = Array(shop["buys"]).empty? ? "It buys nothing." : "It also buys things (sell <item>, value <item>)."
            taxes = eco.taxes_for("buy", cur: cur, amount: 10_000, room: ctx.room, actor: ctx.actor, exempt: shop["tax_exempt"] == true)
            tax = taxes.empty? ? "" : "\nPrices are before #{taxes.map(&:name).join(', ')}."
            back = c.buyback_offers(shop, ctx.actor).empty? ? "" : "\nYou can buy back what you sold here ('buyback')."
            ctx.reply(rows.empty? ? "#{head}\nNothing for sale. #{buys}#{back}" :
                                    "#{head}\n#{Views.table(rows, limited ? %w[# item price stock] : %w[# item price])}\n#{buys}#{tax}#{back}")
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
            offer = find_offer(ctx, shop, words.join(" "))
            if offer.nil? && (car = vehicle_offer(ctx, ctx.args.strip)) # (1.0.36)
              v, cost, = ctx.engine.vehicles.purchase(ctx.actor, car.id)
              next ctx.reply("You buy #{v.name} for #{ctx.engine.economy.fmt(commerce(ctx).currency(shop, ctx.room), cost)}. It waits for you in #{v.room.name}. ('board #{v.name.split.last.downcase}')")
            end
            offer or ctx.fail!("#{shop.name} doesn't sell that. (list)")
            bought(ctx, shop, offer, qty, keeper)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("buyback", **opts, usage: "buyback [number]", help: "Buy back something you sold here, for what you were paid.") do |ctx|
            shop, keeper = shop!(ctx)
            list = commerce(ctx).buyback_offers(shop, ctx.actor)
            ctx.fail!("You have nothing to buy back here.") if list.empty?
            cur = commerce(ctx).currency(shop, ctx.room)
            if ctx.args.to_s.strip.empty?
              rows = list.each_with_index.map { |o, i| [i + 1, o.name, ctx.engine.economy.fmt(cur, o.price * o.stock.to_i)] }
              next ctx.reply("You can buy back:\n#{Views.table(rows, %w[# item price])}\n('buyback <number>')")
            end
            offer = Views.nth(list, ctx.args) or ctx.fail!("Which? ('buyback' lists them)")
            bought(ctx, shop, offer, offer.stock.to_i, keeper)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("haggle", **opts, help: "Try for a better price at the shop here.") do |ctx|
            shop, = shop!(ctx)
            pct = ctx.engine.economy.haggle(shop, ctx.actor)
            ctx.reply(pct.positive? ? "#{shop.name} agrees to #{pct.round(1).to_f}% off for a while." : "#{shop.name} won't come down.")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("sell", **opts, usage: "sell <item>", help: "Sell something you carry to the shop here.") do |ctx|
            ctx.require_args!
            shop, keeper = shop!(ctx)
            item = Targeting.find(ctx.actor.items, ctx.args) or ctx.fail!("You aren't carrying that.")
            name = commerce(ctx).label(item)
            price = commerce(ctx).sell(ctx.actor, shop, item, keeper: keeper)
            cur = commerce(ctx).currency(shop, ctx.room)
            eco = ctx.engine.economy
            ctx.reply("You sell #{name} for #{eco.fmt(cur, price)}. (#{left(eco, cur, ctx.actor.balance(cur))} now)")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("value", **opts, usage: "value <item>", help: "Ask what the shop here would pay for something.") do |ctx|
            ctx.require_args!
            shop, = shop!(ctx)
            item = Targeting.find(ctx.actor.items, ctx.args) or ctx.fail!("You aren't carrying that.")
            q = commerce(ctx).sell_quote(shop, item, ctx.actor)
            eco = ctx.engine.economy
            next ctx.reply("#{shop.name} doesn't buy #{item.name}.") unless q

            tax = q.taxes.empty? ? "" : " (#{eco.fmt(q.cur, q.subtotal)}, less #{eco.describe_taxes(q.taxes, q.cur)})"
            ctx.reply("#{shop.name} would pay #{eco.fmt(q.cur, q.total)} for #{item.name}#{tax}.")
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
            ctx.fail!("#{npc.pn} is a player; just say something.") if npc.is_a?(Character)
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
            lines << (greeting ? "#{npc.pn} says, '#{greeting}'" : "#{npc.pn} has nothing to say.")
            q.note(ctx.actor, "talk", npc.proto_id) if npc.proto_id
            ready = q.active(ctx.actor).select { |quest| quest["giver"] == npc.proto_id }
            ready.each { |quest| lines << "{cyan}#{npc.pn} asks about #{quest.name}.{x} (quest complete #{quest.id})" }
            offered = q.offered_by(ctx.actor, npc)
            offered.each { |quest| lines << "{cyan}#{npc.pn} offers: #{quest.name}{x} - #{quest['summary'].to_s[0, 120]} (quest accept #{quest.id})" }
            ctx.engine.events.publish(:talked, actor: ctx.actor, npc: npc, room: ctx.room)
            ctx.reply(lines.join("\n"))
          end

          # -- staff ------------------------------------------------------------------
          r.register("grant", capability: "admin", category: "admin", usage: "grant <player> <amount> [currency]",
                              help: "Give (or with a negative amount, take) money from an online player.") do |ctx|
            ctx.require_args!(2)
            target = ctx.world.character(ctx.arg(0)) or ctx.fail!("No such player online.")
            amount = Integer(ctx.arg(1), exception: false) or ctx.usage!
            cur = (ctx.arg(2) || ctx.engine.economy.default_currency).downcase
            ctx.fail!("Currencies are identifiers.") unless Attributes::ID.match?(cur)
            eco = ctx.engine.economy
            begin
              if amount.positive?
                eco.issue(to: target, cur: cur, amount: amount, source: "admin", by: ctx.actor, force: true,
                          meta: { "reason" => "grant" })
              elsif amount.negative?
                eco.destroy(from: target, cur: cur, amount: -amount, sink: "admin", by: ctx.actor, meta: { "reason" => "grant" })
              end
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            Log.audit("GRANT #{amount} #{cur} to #{target.name} by #{ctx.actor.name}")
            ctx.reply("#{target.name} now has #{eco.fmt(cur, target.balance(cur))}.")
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

        # A balance after a purchase: a bare number for an implicit currency
        # (as before 0.20), else formatted ("2 gold crowns, 3 silver pennies").
        def left(eco, cur, n) = eco.currency(cur).implicit? ? n.to_s : eco.fmt(cur, n)

        def condition(ctx, item)
          g = ctx.engine.gear
          (g.enabled? && g.gear?(item) && g.appraise(item)["condition"]) || "second-hand"
        end

        def bought(ctx, shop, offer, qty, keeper)
          c = commerce(ctx)
          items, total = c.buy(ctx.actor, shop, offer, qty, keeper: keeper)
          cur = c.currency(shop, ctx.room)
          eco = ctx.engine.economy
          what = items.size == 1 ? c.label(items.first) : "#{items.size} x #{offer.name}"
          ctx.reply("You buy #{what} for #{eco.fmt(cur, total)}. (#{left(eco, cur, ctx.actor.balance(cur))} left)")
          ctx.room.broadcast("#{ctx.actor.pn} buys #{what}.", except: ctx.actor)
        end

        def shop!(ctx)
          shop, keeper = commerce(ctx).shop_in(ctx.room)
          ctx.fail!("There is no shop here.") unless shop
          reason = commerce(ctx).refusal(shop, ctx.room, ctx.actor)
          ctx.fail!(reason) if reason
          [shop, keeper]
        end

        # What a vehicle dealer here sells: [prototype, price, rent a day].
        def vehicle_offers(ctx)
          v = ctx.engine.respond_to?(:vehicles) ? ctx.engine.vehicles : nil
          v&.enabled? ? v.dealer_offers(ctx.actor) : []
        end

        def vehicle_offer(ctx, spec)
          cars = vehicle_offers(ctx).map(&:first)
          return Views.nth(cars, spec.to_i - commerce(ctx).offers(shop!(ctx).first, ctx.actor).size) if spec.match?(/\A\d+\z/)

          want = spec.downcase.split - %w[a an the]
          return nil if want.empty?

          cars.find { |p| want.all? { |x| (p.name.downcase.split + Array(p["keywords"]).map(&:to_s)).any? { |w| w.start_with?(x) } } }
        end

        def find_offer(ctx, shop, spec)
          offers = commerce(ctx).offers(shop, ctx.actor)
          return Views.nth(offers, spec) if spec.match?(/\A\d+\z/)

          n, word = Targeting.parse(spec)
          return nil if n == :all || word.to_s.empty?

          # (1.0.36) every word given, so a full name works, in the plural too:
          # "buy bone arrow", "buy 100 pistol rounds"
          want = word.downcase.split - %w[a an the of]
          want = word.downcase.split if want.empty?
          offers.select do |o|
            have = o.name.downcase.split + Array(o.item ? o.item.keywords : o.proto["keywords"]).map { |k| k.to_s.downcase }
            want.all? { |x| have.any? { |h| h.start_with?(x) || (want.size > 1 && x.size > 3 && h == x.delete_suffix("s")) } }
          end.then { |l| Views.nth(l, n) }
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
            out = lines.empty? ? ["You have no quests."] : [Views.heading(ctx.actor, "Quests", "#{lines.size} active"), *lines]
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
