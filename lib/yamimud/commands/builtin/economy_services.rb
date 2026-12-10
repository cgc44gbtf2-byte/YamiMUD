# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Marketplaces, collections, consignment and special orders, player
      # businesses and contracts (docs/ECONOMY.md). Every change goes
      # through Economy::Markets, Businesses or Contracts, which hold goods
      # and money in escrow and record every movement in the ledger.
      module EconomyServiceCommands
        module_function

        def register(r)
          opts = { category: "economy" }

          r.register("market", aliases: %w[auction auctions], **opts,
                               usage: "market [search words | mine | show <id> | sell <[n] item> for <price> [to <player>] [hours <n>] | " \
                                      "auction <[n] item> from <price> [buyout <price>] [hours <n>] | want <n> <item> at <price> [hours <n>] | " \
                                      "buy <id> [n] | bid <id> <amount> | fill <id> [n] | cancel <id>]",
                               help: "Buy and sell at a marketplace: fixed prices, auctions, buy orders and private offers.") do |ctx|
            market_command(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("collect", **opts, help: "Collect money and goods waiting for you here (sales, refunds, purchases, deliveries).") do |ctx|
            eco = ctx.engine.economy
            got = eco.vault.collect!(ctx.actor) { |place| collectable?(ctx, place) }
            pending = eco.vault.pending(ctx.actor)
            if got.empty?
              msg = pending.empty? ? "Nothing is waiting for you." : "Nothing here; you have things waiting at #{pending.keys.map { |p| eco.vault.place_name(p) }.join(', ')}."
              next ctx.reply(msg)
            end
            lines = got.map do |place, items, money|
              parts = items.map { |i| ctx.engine.gameplay.commerce.label(i) } + money.map { |c, n| eco.fmt(c, n) }
              "From #{eco.vault.place_name(place)}: #{parts.join(', ')}."
            end
            ctx.reply(lines.join("\n"))
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("consign", **opts, usage: "consign <[n] item> for <price>",
                                help: "Leave something with the shop here to sell for you (it keeps a commission).") do |ctx|
            m = ctx.args.to_s.match(/\A(.+?)\s+for\s+(.+)\z/i) or ctx.usage!
            eco = ctx.engine.economy
            shop, = ctx.engine.gameplay.commerce.shop_in(ctx.room)
            ctx.fail!("There is no shop here.") unless shop
            ctx.fail!("#{shop.name} doesn't take goods on consignment.") unless shop["consignment"]
            market = eco.markets.market("shop-#{shop.key}")
            item, qty = carried(ctx, m[1])
            cur, price = money!(ctx, m[2])
            ctx.fail!("#{shop.name} deals in #{eco.currency(market.data['currencies'].first).plural}.") if market.data["currencies"].first && cur.id != market.data["currencies"].first
            l = eco.markets.sell(ctx.actor, market, item, qty: qty, price: price, kind: "consign")
            ctx.reply("#{shop.name} will sell #{l['qty'] > 1 ? "#{l['qty']} x " : ''}#{l['name']} for #{eco.fmt(l['cur'], price)}#{' each' if l['qty'] > 1}, " \
                      "less #{shop['consignment']}% (listing #{l['id']}). Collect the money here.")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("order", **opts, usage: "order [<item> [n] | cancel <number>]",
                              help: "Order something the shop here is out of: paid now, ready at its next delivery.") do |ctx|
            eco = ctx.engine.economy
            shop, = ctx.engine.gameplay.commerce.shop_in(ctx.room)
            ctx.fail!("There is no shop here.") unless shop
            words = ctx.argv.dup
            if words.empty?
              mine = eco.markets.orders(shop).select { |o| o["char"] == ctx.actor.id }
              next ctx.reply(mine.empty? ? "You have no orders here." :
                             mine.each_with_index.map { |o, i| "#{i + 1}. #{o['qty']} x #{ctx.world.prototype(o['proto'])&.name} (#{eco.fmt(o['cur'], o['total'])} paid)" }.join("\n"))
            end
            if words.first.casecmp?("cancel")
              o = eco.markets.cancel_order(ctx.actor, shop, words[1])
              next ctx.reply("Order cancelled; your #{eco.fmt(o['cur'], o['total'])} is returned.")
            end
            qty = words.size > 1 && words.last.match?(/\A\d+\z/) ? words.pop.to_i : 1
            proto = Array(shop["sells"]).filter_map { |ref| ctx.world.prototype(ref) }.find { |p| name_match?(p, words.join(" ")) } or ctx.fail!("#{shop.name} doesn't sell that.")
            o = eco.markets.special_order(ctx.actor, shop, proto, qty.clamp(1, 100))
            ctx.reply("Ordered #{qty} x #{proto.name} for #{eco.fmt(o['cur'], o['total'])}. Collect it here once it comes in.")
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("business", aliases: %w[biz], **opts,
                                 usage: "business [info [name] | found <name> [kind] | join <name> | hire <player> <role> [wage <amount>] | hire npc <npc> [wage <amount>] | " \
                                        "fire <name> | role <role> [perms...] | stock <item> [price <amount>] | unstock <n> | price <n> <amount> | inventory | " \
                                        "deposit <amount> | withdraw <amount> | dividend <amount> | statement [days] | history | share <player> <percent> | " \
                                        "transfer <player> | vending on|off | auction on [commission <pct>] | auction off | facility [add <recipe | blueprint:id> [every <hours>] [count <n>] | remove <n>] | " \
                                        "sell <price> [to <player>] | sell off | forsale | buy <name> | close [confirm] | " \
                                        "bank [interest <pct> | fee <amount> every <days> | deposit_fee <pct> | limit <amount> | currencies <a,b>] | " \
                                        "lend <player> <amount> [interest <pct>] [days <n>] [secured <value>] [basis loan|outstanding] | loans | release <loan> <thing | amount> | forgive <loan>]",
                                 help: "Found and run a business: staff, stock, prices, payroll, accounts and statements.") do |ctx|
            business_command(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("contract", aliases: %w[contracts], **opts,
                                 usage: "contract [board | show <id> | post <kind> <term: value; ...> | accept <id> | deliver <id> | return <id> | complete <id> | cancel <id>]",
                                 help: "Post, take and keep contracts: deliveries, orders, repairs, services, employment and rentals.") do |ctx|
            contract_command(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
        end

        # -- helpers ------------------------------------------------------------------------------------

        def money!(ctx, text)
          ctx.engine.economy.parse_money(text.to_s.strip, at: ctx.actor) || ctx.fail!("How much? (#{text})")
        end

        # [item, qty] from "3 fish" / "fish" among what the actor carries.
        def carried(ctx, spec)
          qty = nil
          if (m = spec.strip.match(/\A(\d+)\s+(.+)\z/))
            qty = m[1].to_i
            spec = m[2]
          end
          list = ctx.actor.items.reject { |i| Gear::ItemData.reserved(i) || Gear::ItemData.worn?(i) || ctx.engine.economy.coin_currency(i) }
          item = Targeting.find(list, spec) or ctx.fail!("You aren't carrying #{spec}.")
          [item, qty]
        end

        def name_match?(proto, text)
          w = text.to_s.downcase.strip
          return false if w.empty?

          proto.id == w || proto.name.downcase.include?(w) || Array(proto["keywords"]).any? { |k| k.to_s.downcase == w }
        end

        # An item prototype by id or name.
        def find_proto(ctx, text)
          w = text.to_s.strip
          p = ctx.world.prototype(w)
          return p if p&.kind == "item"

          found = nil
          ctx.world.each_prototype { |x| found ||= x if x.kind == "item" && name_match?(x, w) }
          found or ctx.fail!("There is no such thing as #{w}.")
        end

        def collectable?(ctx, place)
          eco = ctx.engine.economy
          kind, id = place.split(":", 2)
          case kind
          when "market"
            m = eco.markets.market(id)
            m.nil? || eco.markets.reachable?(m, ctx.actor) # (a marketplace that is gone: anywhere)
          when "shop"
            shop, = ctx.engine.gameplay.commerce.shop_in(ctx.room)
            shop&.key == id || ctx.engine.gameplay.index.get("shop", id).nil?
          when "business" then eco.businesses.get(id).nil? || eco.businesses.get(id)["room"] == ctx.room.id
          when "dest" then ctx.room.id == id || ctx.world.room(id).nil? # (a shipment's destination or origin)
          else true # contracts and anything else: anywhere
          end
        end

        def hours_opt(text)
          return [text, nil] unless (m = text.match(/\A(.*?)\s+hours?\s+(\d+(?:\.\d+)?)\s*\z/i))

          [m[1], m[2].to_f]
        end

        # -- market ---------------------------------------------------------------------------------------

        def market_command(ctx)
          eco = ctx.engine.economy
          mk = eco.markets
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.rest(1).to_s.strip
          case sub
          when "", "list", "search", "browse"
            list = mk.search(ctx.actor, words: rest)
            here = mk.here(ctx.actor)
            ctx.fail!("There is no marketplace here.") if here.empty?
            eco.gmcp(ctx.actor, "Economy.Market", mk.payload(list, ctx.actor).merge("markets" => here.map(&:name)))
            head = "{bwhite}#{here.map(&:name).join(', ')}{x}"
            ctx.reply(list.empty? ? "#{head}\nNothing listed#{" matching #{rest}" unless rest.empty?}." :
                      "#{head}\n#{Views.table(list.first(40).map { |l| mk.describe(l, ctx.actor) }, %w[id kind what price seller ends])}")
          when "mine"
            list = mk.search(ctx.actor, mine: true)
            ctx.reply(list.empty? ? "You have nothing listed." : Views.table(list.map { |l| mk.describe(l, ctx.actor) }, %w[id kind what price seller ends]))
          when "show", "look"
            l = mk.listings[rest] or ctx.fail!("There is no listing #{rest}.")
            ctx.fail!("That listing is private.") if l["to"] && l["to"] != ctx.actor.id && l["seller"] != ctx.actor.id
            row = mk.describe(l, ctx.actor)
            items = Array(l["items"]).filter_map { |id| ctx.world.find(id) }
            detail = items.first && ctx.engine.gear.enabled? && ctx.engine.gear.gear?(items.first) ? ctx.engine.gear.appraise(items.first) : nil
            ctx.reply("#{row[0]}: #{row[2]} (#{row[1]}), #{row[3]}, from #{row[4]}, ends in #{row[5]}." +
                      (detail ? "\nCondition #{detail['condition']}, quality #{detail['quality'] || '-'}, worth about #{detail['total']}." : "") +
                      (items.first ? "\n#{items.first.description}" : ""))
          when "sell", "list_item", "offer"
            text, hours = hours_opt(rest)
            m = text.match(/\A(.+?)\s+for\s+(.+?)(?:\s+to\s+(\S+))?\z/i) or ctx.usage!
            item, qty = carried(ctx, m[1])
            cur, price = money!(ctx, m[2])
            to = m[3] && (ctx.world.character(m[3]) || eco.find_character(m[3]) || ctx.fail!("There is no player #{m[3]}."))
            market = mk.here!(ctx.actor, cur: cur.id)
            l = mk.sell(ctx.actor, market, item, qty: qty, price: price, to: to, hours: hours, cur: cur.id)
            ctx.reply("Listed #{l['qty'] > 1 ? "#{l['qty']} x " : ''}#{l['name']} for #{eco.fmt(l['cur'], price)}#{' each' if l['qty'] > 1} " \
                      "(#{l['id']}#{", for #{l['to_name']} only" if l['to']}#{", fee #{eco.fmt(l['cur'], l['fee'])}" if l['fee'].to_i.positive?}).")
          when "auction"
            text, hours = hours_opt(rest)
            m = text.match(/\A(.+?)\s+(?:from|start(?:ing)?(?:\s+at)?)\s+(.+?)(?:\s+buyout\s+(.+))?\z/i) or ctx.usage!
            item, qty = carried(ctx, m[1])
            cur, start = money!(ctx, m[2])
            buyout = m[3] && money!(ctx, m[3])[1]
            l = mk.auction(ctx.actor, mk.here!(ctx.actor, cur: cur.id), item, qty: qty, start: start, buyout: buyout, hours: hours, cur: cur.id)
            ctx.reply("#{l['name']} is up for auction from #{eco.fmt(l['cur'], start)}#{", buyout #{eco.fmt(l['cur'], buyout)}" if buyout} (#{l['id']}).")
          when "want", "order"
            text, hours = hours_opt(rest)
            m = text.match(/\A(\d+)\s+(.+?)\s+at\s+(.+)\z/i) or ctx.usage!
            proto = find_proto(ctx, m[2])
            cur, price = money!(ctx, m[3])
            l = mk.want(ctx.actor, mk.here!(ctx.actor, cur: cur.id), proto, qty: m[1].to_i, price: price, hours: hours, cur: cur.id)
            ctx.reply("Buy order #{l['id']}: #{l['qty']} x #{l['name']} at #{eco.fmt(l['cur'], price)} each (#{eco.fmt(l['cur'], price * l['qty'])} held).")
          when "buy"
            id, n = rest.split
            items, total = mk.buy(ctx.actor, id, qty: n&.to_i)
            ctx.reply("You buy #{items.map { |i| ctx.engine.gameplay.commerce.label(i) }.join(', ')} for #{eco.fmt(mk.history.last&.[]('cur') || eco.default_currency(ctx.room), total)}.")
          when "bid"
            id, amount = rest.split(/\s+/, 2)
            l0 = mk.listings[id.to_s] or ctx.fail!("There is no listing #{id}.")
            c0, n = ctx.engine.economy.parse_money(amount.to_s, default: l0["cur"]) || ctx.fail!("How much?")
            ctx.fail!("Bid in #{c0.plural == eco.currency(l0['cur']).plural ? '' : eco.currency(l0['cur']).plural}.") if c0.id != l0["cur"]
            l = mk.bid(ctx.actor, id, n)
            ctx.reply("You bid #{eco.fmt(l['cur'], n)} for #{l['name']}. It is held until you are outbid or the auction ends.")
          when "fill", "sellto"
            id, n = rest.split
            qty, gross = mk.fill(ctx.actor, id, qty: n&.to_i)
            ctx.reply("You fill order #{id} with #{qty}; #{eco.fmt(mk.listings[id]&.[]('cur') || eco.default_currency(ctx.room), gross)} before commission (collect it here).")
          when "cancel", "withdraw"
            l = mk.cancel(ctx.actor, rest)
            ctx.reply("Listing #{l['id']} withdrawn.")
          else
            ctx.usage!
          end
        end

        # -- business -------------------------------------------------------------------------------------

        def business!(ctx, name = nil)
          bs = ctx.engine.economy.businesses
          if name && !name.empty?
            b = bs.find(name) or ctx.fail!("There is no business called #{name}.")
            return b
          end
          here = bs.at(ctx.room)
          return here if here && bs.role(here, ctx.actor)

          mine = bs.of(ctx.actor)
          ctx.fail!("You have no business.") if mine.empty?
          ctx.fail!("Which business? Go to its premises.") if mine.size > 1
          mine.first
        end

        def business_command(ctx)
          eco = ctx.engine.economy
          bs = eco.businesses
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.rest(1).to_s.strip
          case sub
          when ""
            mine = bs.of(ctx.actor)
            ctx.reply(mine.empty? ? "You have no business ('business found <name> [kind]' on premises)." :
                      mine.map { |b| "#{b['name']} (#{b['kind']}, #{bs.role(b, ctx.actor)}) at #{ctx.world.room(b['room'])&.name}" }.join("\n"))
          when "info"
            b = business!(ctx, rest)
            bal = eco.ledger.balances(bs.account(b)).map { |c, n| eco.fmt(c, n) }.join(", ")
            people = b["members"].map { |id, r| "#{b['names'][id]} (#{r}#{", #{eco.fmt(b['currency'], b['wages'][id])}/day" if b['wages'][id]})" } +
                     b["npcs"].map { |id| "#{b['names'][id]} (NPC#{", #{eco.fmt(b['currency'], b['wages'][id])}/day" if b['wages'][id]})" }
            lines = ["{bwhite}#{b['name']}{x}, a #{b['kind'].tr('_', ' ')} at #{ctx.world.room(b['room'])&.name}",
                     "Owners: #{b['owners'].map { |id, s| "#{b['names'][id]} #{s}%" }.join(', ')}",
                     "People: #{people.empty? ? 'none' : people.join(', ')}"]
            lines << "Account: #{bal.empty? ? 'empty' : bal}" if bs.can?(b, ctx.actor, "view")
            lines << "Auction house: commission #{b.dig('market', 'commission')}%" if b["market"]
            eco.gmcp(ctx.actor, "Economy.Business", bs.payload(b, ctx.actor))
            ctx.reply(lines.join("\n"))
          when "found", "create", "open"
            words = rest.split
            kind = words.size > 1 && Array(bs.settings["kinds"]).include?(words.last) ? words.pop : "store"
            b = bs.create(ctx.actor, words.join(" "), kind: kind)
            ctx.reply("You found #{b['name']}, a #{kind.tr('_', ' ')}, here. ('business' to manage it; customers 'list' and 'buy' while you or your staff are here.)")
          when "join"
            b = business!(ctx, rest)
            bs.join(b, ctx.actor)
            ctx.reply("You join #{b['name']} as #{b['members'][ctx.actor.id]}.")
          when "hire"
            b = business!(ctx)
            wage = nil
            if (m = rest.match(/\A(.*?)\s+wage\s+(.+)\z/i))
              rest = m[1]
              wage = money!(ctx, m[2])[1]
            end
            if (m = rest.match(/\Anpc\s+(.+)\z/i))
              npc = Targeting.find(ctx.room.actors.select { |a| a.is_a?(Mobile) }, m[1]) or ctx.fail!("They aren't here.")
              bs.hire_npc(b, ctx.actor, npc, wage: wage)
              return ctx.reply("#{npc.name} now works for #{b['name']}.")
            end
            who, role = rest.split
            target = Targeting.find(ctx.room.actors.select { |a| a.is_a?(Character) }, who.to_s) or ctx.fail!("They aren't here.")
            bs.invite(b, ctx.actor, target, (role || "employee").downcase, wage: wage)
            ctx.reply("You offer #{target.name} a place as #{role || 'employee'}.")
          when "fire"
            b = business!(ctx)
            id = b["names"].find { |_, n| n.downcase.start_with?(rest.downcase) }&.first or ctx.fail!("No one called #{rest} works here.")
            bs.fire(b, ctx.actor, id)
            ctx.reply("#{b['names'][id]} no longer works for #{b['name']}.")
          when "role", "roles"
            b = business!(ctx)
            if rest.empty?
              return ctx.reply((b["roles"] || Economy::Businesses::DEFAULT_ROLES).map { |n, p| "#{n}: #{p.join(' ')}" }.join("\n"))
            end
            name, *perms = rest.downcase.split
            bs.set_role(b, ctx.actor, name, perms)
            ctx.reply(perms.empty? ? "Role #{name} removed." : "#{name}: #{perms.join(' ')}.")
          when "stock"
            b = business!(ctx)
            ctx.fail!("Stock it at #{b['name']}.") unless ctx.room.id == b["room"]
            price = nil
            if (m = rest.match(/\A(.*?)\s+(?:price|for|at)\s+(.+)\z/i))
              rest = m[1]
              price = money!(ctx, m[2])[1]
            end
            item, = carried(ctx, rest)
            bs.stock(b, ctx.actor, item, price)
            ctx.reply("#{item.name} is in #{b['name']}'s stock#{" at #{eco.fmt(b['currency'], price)}" if price}.")
          when "inventory", "stockroom"
            b = business!(ctx)
            bs.can!(b, ctx.actor, "view")
            sf = bs.storefront(b)
            rows = bs.inventory(b).each_with_index.map do |i, n|
              [n + 1, ctx.engine.gameplay.commerce.label(i), eco.fmt(b['currency'], eco.unit_price(sf, ctx.world.room(b['room']), nil, proto: ctx.world.prototype(i.proto_id), item: i, side: :buy).first)]
            end
            ctx.reply(rows.empty? ? "#{b['name']} has nothing in stock." : Views.table(rows, %w[# item price]))
          when "unstock", "price"
            b = business!(ctx)
            n, amount = rest.split(/\s+/, 2)
            item = Views.nth(bs.inventory(b), n) or ctx.fail!("There is no item #{n} in stock ('business inventory').")
            if sub == "unstock"
              ctx.fail!("Take it back at #{b['name']}.") unless ctx.room.id == b["room"]
              bs.unstock(b, ctx.actor, item)
              ctx.reply("You take #{item.name} out of stock.")
            else
              bs.set_price(b, ctx.actor, item, money!(ctx, amount)[1])
              ctx.reply("#{item.name} now sells for #{eco.fmt(b['currency'], b['prices'][item.id])}.")
            end
          when "deposit", "withdraw", "dividend"
            b = business!(ctx)
            cur, n = money!(ctx, rest)
            bs.public_send(sub, b, ctx.actor, cur.id, n)
            ctx.reply({ "deposit" => "You put #{cur.format(n)} into #{b['name']}'s account.",
                        "withdraw" => "You take #{cur.format(n)} from #{b['name']}'s account.",
                        "dividend" => "#{b['name']} pays #{cur.format(n)} to its owners." }[sub])
          when "statement", "accounts"
            b = business!(ctx)
            bs.can!(b, ctx.actor, "view")
            days = (rest.to_i.positive? ? rest.to_i : 7).clamp(1, 90)
            st = bs.statement(b, days: days)
            lines = ["{bwhite}#{b['name']}: the last #{days} days{x}"]
            st.each do |cur, rows|
              rows.sort_by { |_, v| -v }.each { |k, v| lines << format("  %-14s %s%s", k, v.negative? ? "-" : " ", eco.fmt(cur, v.abs)) }
              lines << format("  %-14s %s%s", "net", rows.values.sum.negative? ? "-" : " ", eco.fmt(cur, rows.values.sum.abs))
            end
            bal = eco.ledger.balances(bs.account(b)).map { |c, v| eco.fmt(c, v) }.join(", ")
            lines << "Balance: #{bal.empty? ? 'nothing' : bal}"
            ctx.reply(lines.join("\n"))
          when "history"
            b = business!(ctx)
            bs.can!(b, ctx.actor, "view")
            rows = eco.ledger.history(bs.account(b), limit: 20).map do |t|
              d = t["legs"].select { |id, _, _| id == bs.account(b) }.sum { |_, _, x| x }
              cur = t["legs"].find { |id, _, _| id == bs.account(b) }&.[](1)
              [t["id"], Time.at(t["at"].to_f).utc.strftime("%m-%d %H:%M"), t["type"], "#{d.negative? ? '-' : '+'}#{cur ? eco.fmt(cur, d.abs) : d}"]
            end
            ctx.reply(rows.empty? ? "No transactions yet." : Views.table(rows, %w[id when what amount]))
          when "share"
            b = business!(ctx)
            who, pct = rest.split
            target = ctx.world.character(who.to_s) or ctx.fail!("#{who} isn't here.")
            bs.set_owner_share(b, ctx.actor, target, pct.to_i)
            ctx.reply("Ownership of #{b['name']}: #{b['owners'].map { |id, s| "#{b['names'][id]} #{s}%" }.join(', ')}.")
          when "transfer", "give"
            b = business!(ctx)
            target = Targeting.find(ctx.room.actors.select { |a| a.is_a?(Character) && !a.equal?(ctx.actor) }, rest) or ctx.fail!("They aren't here.")
            bs.transfer!(b, ctx.actor, target)
            target.send_text("{yellow}#{ctx.actor.name} gives you #{b['name']}.{x}")
            ctx.reply("#{b['name']} now belongs to #{target.name}.")
          when "facility", "facilities", "production"
            b = business!(ctx)
            prod = eco.production
            fs = (b["facilities"] ||= {})
            words = rest.split
            case words.first.to_s.downcase
            when "", "list"
              list = prod.of_businesses.select { |f| f.business == b["id"] }
              return ctx.reply(list.empty? ? "#{b['name']} makes nothing ('business facility add <recipe> [every <hours>] [count <n>]')." :
                               list.each_with_index.map { |f, i| s = prod.status(f); "#{i + 1}. #{s['makes'].join(', ')} every #{(s['every'] / 3600.0).round(2)}h: #{s['runs']} runs, #{s['made']} made#{"; held up: #{s['why']}" if s['why']}" }.join("\n"))
            when "add"
              bs.can!(b, ctx.actor, "manage")
              rid = words[1] or ctx.usage!
              blueprint = rid.start_with?("blueprint:") ? rid.delete_prefix("blueprint:") : nil
              unless blueprint
                ctx.engine.gear.defs.recipe(rid) || ctx.fail!("There is no recipe #{rid}.")
              end
              every = ((rest[/every\s+(\d+(?:\.\d+)?)/i, 1] || "1").to_f * 3600).round
              count = (rest[/count\s+(\d+)/i, 1] || 1).to_i
              id = (fs.keys.map(&:to_i).max || 0) + 1
              fs[id.to_s] = { "recipe" => blueprint ? nil : rid, "blueprint" => blueprint, "every" => every, "count" => count }.compact
              bs.save!
              return ctx.reply("#{b['name']} will make #{rid} every #{(every / 3600.0).round(2)}h (a hired NPC works it, from the stock).")
            when "remove"
              bs.can!(b, ctx.actor, "manage")
              key = Views.nth(fs.keys, words[1]) or ctx.fail!("There is no facility #{words[1]}.")
              fs.delete(key)
              bs.save!
              return ctx.reply("Facility removed.")
            else ctx.usage!
            end
          when "vending"
            b = business!(ctx)
            bs.can!(b, ctx.actor, "manage")
            b["vending"] = rest.casecmp?("on")
            bs.save!
            ctx.reply("#{b['name']} #{b['vending'] ? 'sells with nobody minding the shop' : 'sells only while someone is minding it'}.")
          when "auction"
            b = business!(ctx)
            bs.can!(b, ctx.actor, "manage")
            ctx.fail!("Only an auction house can run auctions.") unless b["kind"] == "auction_house"
            if rest.downcase.start_with?("off")
              open = eco.markets.listings.values.select { |l| l["market"] == "biz-#{b['id']}" && l["state"] == "open" }
              open.each { |l| eco.markets.cancel(ctx.actor, l["id"], staff: true) } # (goods and bids go back)
              b.delete("market")
              bs.save!
              return ctx.reply("#{b['name']} no longer runs a marketplace.")
            end
            pct = rest[/commission\s+(\d+(?:\.\d+)?)/i, 1] || "5"
            max = Economy.rational(eco.policy("markets")["max_commission"].to_s, "max_commission", max: 100)
            ctx.fail!("The commission may be at most #{max.to_f}%.") if Economy.rational(pct, "commission", max: 100) > max
            b["market"] = { "commission" => pct, "deliver" => "collect" }
            bs.save!
            ctx.reply("#{b['name']} runs a marketplace here, taking #{pct}% of each sale.")
          when "sell"
            b = business!(ctx)
            if rest.casecmp?("off") || rest.casecmp?("cancel")
              bs.withdraw_sale(b, ctx.actor)
              return ctx.reply("#{b['name']} is no longer for sale.")
            end
            m = rest.match(/\A(.+?)(?:\s+to\s+(\S+))?\z/i) or ctx.usage!
            cur, amount = eco.parse_money(m[1], at: ctx.actor) || ctx.fail!("How much? ('business sell 50 gold')")
            to = m[2] && (ctx.world.character(m[2]) || ctx.fail!("#{m[2]} isn't in the game."))
            s = bs.offer_for_sale(b, ctx.actor, amount, cur.id, to: to)
            ctx.reply("#{b['name']} is for sale for #{eco.fmt(s['cur'], s['price'])}#{" to #{s['to_name']}" if s['to_name']}. " \
                      "A buyer takes it at its premises with 'business buy #{b['name']}': account, stock, staff and all. ('business sell off' to withdraw)")
          when "forsale", "market"
            list = bs.for_sale(ctx.actor)
            return ctx.reply("No business is for sale.") if list.empty?

            rows = list.map { |x| [x["name"], x["kind"].tr("_", " "), ctx.world.room(x["room"])&.name.to_s, eco.fmt(x["sale"]["cur"], x["sale"]["price"])] }
            ctx.reply(Views.table(rows, %w[business kind where price]))
          when "buy"
            b = bs.find(rest) or ctx.fail!("There is no business called #{rest}.")
            s = b["sale"] || ctx.fail!("#{b['name']} isn't for sale.")
            bs.buy(b, ctx.actor)
            ctx.reply("You buy #{b['name']} for #{eco.fmt(s['cur'], s['price'])}. It is yours: 'business info'.")
          when "bank"
            b = business!(ctx)
            words = rest.split
            unless words.empty?
              key = words.shift.downcase
              val = words.join(" ")
              terms = case key
                      when "interest", "deposit_fee" then { key => val.delete("%") }
                      when "fee"
                        m = val.match(/\A(.+?)\s+every\s+(\d+(?:\.\d+)?)\z/i) or ctx.fail!("business bank fee <amount> every <days>")
                        c, n = eco.parse_money(m[1], at: ctx.actor) || ctx.fail!("How much?")
                        { "fee" => { "amount" => n, "currency" => c.id, "every" => (m[2].to_f * 86_400).round } }
                      when "limit"
                        c, n = eco.parse_money(val, at: ctx.actor) || ctx.fail!("How much a day?")
                        { "withdraw_limit" => ((b["bank"] || {})["withdraw_limit"] || {}).merge(c.id => n) }
                      when "currencies" then { "currencies" => val.split(/[\s,]+/).map { |x| eco.currency(x).id } }
                      else ctx.fail!("Terms: interest, fee, deposit_fee, limit, currencies.")
                      end
              bs.set_bank_terms(b, ctx.actor, terms)
            end
            ctx.fail!("#{b['name']} isn't a bank.") unless bs.bank?(b)
            bs.can!(b, ctx.actor, "view")
            cfg = b["bank"] || {}
            cur = b["currency"]
            accts = bs.bank_accounts(b)
            held = accts.each_with_object(Hash.new(0)) { |a, h| a["bal"].each { |c, n| h[c] += n } }
            lines = ["{bwhite}#{b['name']}{x}, a bank at #{ctx.world.room(b['room'])&.name}",
                     "Interest: #{cfg['interest'] || 0}% a year (paid from #{b['name']}'s account)",
                     "Fee: #{cfg['fee'] ? "#{eco.fmt(cfg['fee']['currency'] || cur, cfg['fee']['amount'])} every #{(cfg['fee']['every'].to_i / 86_400.0).round(1)} days" : 'none'}; " \
                     "deposit fee #{cfg['deposit_fee'] || 0}%#{"; at most #{cfg['withdraw_limit'].map { |c, n| eco.fmt(c, n) }.join(', ')} a day out" if cfg['withdraw_limit']}",
                     "Currencies: #{(Array(cfg['currencies']).empty? ? [cur] : cfg['currencies']).join(', ')}",
                     "Accounts: #{accts.size}, holding #{held.empty? ? 'nothing' : held.map { |c, n| eco.fmt(c, n) }.join(', ')} (the depositors' money)",
                     "Its own money: #{eco.ledger.balances(bs.account(b)).map { |c, n| eco.fmt(c, n) }.join(', ').then { |x| x.empty? ? 'none' : x }}"]
            ctx.reply(lines.join("\n"))
          when "lend"
            b = business!(ctx)
            basis = rest[/\s+basis\s+(loan|outstanding)\b/i, 1]&.downcase
            rest = rest.sub(/\s+basis\s+(loan|outstanding)\b/i, "")
            m = rest.match(/\A(\S+)\s+(.+?)(?:\s+interest\s+(\d+(?:\.\d+)?)%?)?(?:\s+days\s+(\d+(?:\.\d+)?))?(?:\s+secured\s+(.+?))?\z/i) or ctx.usage!
            who = ctx.world.character(m[1]) or ctx.fail!("#{m[1]} isn't in the game.")
            cur, amount = eco.parse_money(m[2], at: ctx.actor) || ctx.fail!("How much?")
            secured = m[5] && (eco.parse_money(m[5], default: cur.id, at: ctx.actor) || ctx.fail!("Secured by how much?"))[1]
            l, record = bs.offer_loan(b, ctx.actor, who, amount, cur.id, rate: m[3] || "0", days: (m[4] || 7).to_f, secured: secured, basis: basis)
            ctx.reply("#{b['name']} offers #{who.name} #{eco.fmt(cur.id, amount)}, #{eco.fmt(cur.id, l['owed'])} to repay within #{l['days'].round(1)} days, " \
                      "secured by #{eco.fmt(cur.id, l['secured'])} of collateral#{', less as it is repaid' if l['basis'] == 'outstanding'} " \
                      "(loan #{l['id']}; the offer stands an hour)." \
                      "#{" #{who.name}'s record: #{record['foreclosures']} foreclosure(s)." if record['foreclosures'].to_i.positive?}")
          when "loans"
            b = business!(ctx)
            bs.can!(b, ctx.actor, "view")
            rows = bs.loans(b).values.map do |l|
              [l["id"], l["borrower_name"], eco.fmt(l["cur"], l["principal"]), "#{eco.fmt(l['cur'], l['repaid'])} of #{eco.fmt(l['cur'], l['owed'])}",
               l["state"], l["due"] && l["state"] == "active" ? "#{((l['due'] - eco.wall_now) / 86_400.0).round(1)}d" : "", pledge_text(eco, l)]
            end
            ctx.reply(rows.empty? ? "#{b['name']} has lent nothing." : Views.table(rows, %w[loan borrower lent repaid state due collateral]))
          when "release" # the bank gives back some collateral (or all of it)
            b = business!(ctx)
            lid, thing = rest.split(/\s+/, 2)
            l = bs.loan!(b, lid.to_s)
            what = EconomyCommands.pledged_thing(ctx, eco, l, thing)
            kind, entry, value = bs.release_part(ctx.actor, b, l, what, by_bank: true)
            ctx.reply("#{b['name']} gives back #{kind == :money ? eco.fmt(l['cur'], value) : entry[1]} from loan #{l['id']} " \
                      "(collateral now #{eco.fmt(l['cur'], bs.collateral_now(b, l))} of #{eco.fmt(l['cur'], bs.required_collateral(l))} needed).")
          when "forgive"
            b = business!(ctx)
            l = bs.forgive(b, ctx.actor, rest)
            ctx.reply("Loan #{l['id']} to #{l['borrower_name']} is #{l['state']}.")
          when "close"
            b = business!(ctx)
            unless rest.casecmp?("confirm")
              if (why = bs.closing_problem(b))
                ctx.fail!(why)
              end
              pv = bs.closing_preview(b)
              lines = ["Closing #{b['name']} is for good:",
                       "  its money (#{pv['money'].empty? ? 'none' : pv['money'].map { |c, n| eco.fmt(c, n) }.join(', ')}) is shared out among the owners by their shares;",
                       "  its stock (#{pv['stock']} lot(s)) and warehouse goods (#{pv['stored']}) come to you, to collect here and at the warehouses;"]
              lines << "  its #{pv['listings']} open auction(s) and order(s) are cancelled;" if pv["listings"].positive?
              lines << "  its #{pv['facilities']} facility(ies) stop;" if pv["facilities"].positive?
              lines << "  its #{pv['deposits']} customer account(s) are paid out to their owners;" if pv["deposits"].positive?
              lines << "  its #{pv['staff']} member(s) and hired NPC(s) are let go."
              lines << "Type 'business close confirm' to close it."
              return ctx.reply(lines.join("\n"))
            end
            out = bs.close(b, ctx.actor)
            ctx.reply("#{b['name']} is closed.#{" Shared out: #{out['money'].map { |c, n| eco.fmt(c, n) }.join(', ')}." unless out['money'].empty?}" \
                      "#{" #{out['items'] + out['stored']} lot(s) of goods are yours ('collect')." if (out['items'] + out['stored']).positive?}")
          else
            ctx.usage!
          end
        end

        def pledge_text(eco, l)
          pl = l["pledge"] or return "#{eco.fmt(l['cur'], l['secured'])} needed"
          parts = pl["items"].map { |_, name, q| q > 1 ? "#{q} x #{name}" : name }
          parts.concat(Array(pl["vehicles"]).map { |_, name, _| "#{name} (vehicle)" })
          parts.concat(Array(pl["businesses"]).map { |_, name, _| "#{name} (business)" })
          parts << eco.fmt(l["cur"], pl["money"]) if pl["money"].to_i.positive?
          "#{parts.join(', ')} (#{eco.fmt(l['cur'], pl['worth'])})"
        end

        # -- contracts ------------------------------------------------------------------------------------

        def contract_command(ctx)
          eco = ctx.engine.economy
          cs = eco.contracts
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.rest(1).to_s.strip
          case sub
          when "", "mine"
            list = cs.mine(ctx.actor).reject { |c| %w[done failed cancelled].include?(c["state"]) }
            ctx.reply(list.empty? ? "You have no contracts ('contract board' lists open ones)." :
                      Views.table(list.map { |c| [c["id"], c["state"], c["client_name"], c["contractor_name"] || "-", cs.summary(c)] }, %w[id state client contractor terms]))
          when "board", "list", "open"
            list = cs.board(ctx.actor)
            ctx.reply(list.empty? ? "No contracts are open." :
                      Views.table(list.first(40).map { |c| [c["id"], c["client_name"], cs.summary(c)] }, %w[id client terms]))
          when "show"
            c = cs.get!(rest)
            lines = ["#{c['id']} (#{c['state']}): #{cs.summary(c)}", "Client: #{c['client_name']}#{"; contractor: #{c['contractor_name']}" if c['contractor_name']}"]
            lines << "For #{c['to_name']} only." if c["to"]
            lines << "Deliver at #{ctx.world.room(c['room'])&.name}." if c["room"]
            lines << "Due in #{((c['due'] - eco.wall_now) / 3600.0).round(1)}h." if c["due"]
            lines << "Cancelling: the client forfeits #{c['penalty']}% of the pay to the contractor; a contractor forfeits the deposit." if c["penalty"].to_i.positive?
            ctx.reply(lines.join("\n"))
          when "post", "offer"
            kind, terms = rest.split(/\s+/, 2)
            t = parse_terms(ctx, terms.to_s)
            t["kind"] = kind.to_s.downcase
            c = cs.post(ctx.actor, t)
            ctx.reply("Contract #{c['id']} posted: #{cs.summary(c)}.")
          when "accept", "take"
            c = cs.accept(ctx.actor, rest)
            ctx.reply("You take contract #{c['id']}: #{cs.summary(c)}. Due in #{(c['hours'].to_f).round(1)}h.")
          when "deliver"
            c = cs.deliver(ctx.actor, rest)
            ctx.reply("Contract #{c['id']} delivered and complete.")
          when "return"
            c = cs.give_back(ctx.actor, rest)
            ctx.reply("You return #{c['item_name']}; contract #{c['id']} is complete.")
          when "complete", "confirm"
            c = cs.confirm(ctx.actor, rest)
            ctx.reply("Contract #{c['id']} is complete.")
          when "cancel"
            c = cs.cancel(ctx.actor, rest)
            ctx.reply("Contract #{c['id']} cancelled.")
          else
            ctx.usage!
          end
        end

        # "goods: 3 salted fish, 2 bread; pay: 4 silver; hours: 2; to: Bree; here"
        def parse_terms(ctx, text)
          t = {}
          eco = ctx.engine.economy
          text.split(";").map(&:strip).reject(&:empty?).each do |part|
            key, val = part.split(/\s*:\s*/, 2)
            key = key.to_s.downcase.strip
            case key
            when "here" then t["here"] = true
            when "goods"
              t["goods"] = val.to_s.split(",").map do |g|
                n, name = g.strip.match(/\A(\d+)\s+(.+)\z/)&.captures || [1, g.strip]
                [find_proto(ctx, name).id, n.to_i.clamp(1, 1000)]
              end
            when "pay", "deposit", "fee", "wage"
              cur, n = money!(ctx, val)
              t["cur"] ||= cur.id
              ctx.fail!("Use one currency in a contract.") if t["cur"] != cur.id
              t[key] = n
            when "hours", "every", "periods", "penalty", "condition" then t[key] = val.to_f
            when "to"
              t["to"] = ctx.world.character(val.to_s.strip) || eco.find_character(val.to_s.strip) || ctx.fail!("There is no player #{val}.")
            when "item"
              t["item"], = carried(ctx, val.to_s)
            when "vehicle"
              t["vehicle"] = Targeting.find(ctx.room.contents.select { |e| e.is_a?(Vehicle) }, val.to_s) || ctx.fail!("You don't see that vehicle here.")
            when "service" then t["service"] = val.to_s
            else ctx.fail!("Unknown term #{key} (goods, pay, deposit, fee, wage, hours, every, periods, penalty, condition, to, item, vehicle, service, here).")
            end
          end
          t
        end
      end
    end
  end
end
