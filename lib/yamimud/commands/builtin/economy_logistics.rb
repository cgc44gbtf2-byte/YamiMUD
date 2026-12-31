# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Warehouses, freight and shipments, production facilities, and the
      # short forms of the economy's commands (docs/ECONOMY.md). The short
      # forms run the full commands, so they behave (and fail) the same way:
      #   offer / accept / cancel  -> trade offer / accept / cancel
      #   bid <id> <amount>        -> market bid;   buyout <id> -> market buy
      #   stock / price / payroll  -> business stock / price / wages
      # ('transfer' stays the staff command that moves players: money moves
      # with 'pay' and 'bank transfer'.)
      module EconomyLogisticsCommands
        module_function

        def register(r)
          opts = { category: "economy" }

          r.register("shop", **opts, help: "What the shop here is: who keeps it, what it buys and sells, its hours, taxes and services.") do |ctx|
            c = ctx.engine.gameplay.commerce
            eco = ctx.engine.economy
            shop, keeper = c.shop_in(ctx.room)
            ctx.fail!("There is no shop here.") unless shop
            cur = c.currency(shop, ctx.room)
            buys = Array(shop["buys"])
            lines = ["{bwhite}#{shop.name}{x}#{" (kept by #{keeper.name})" if keeper}, dealing in #{eco.currency(cur).plural}"]
            lines << "Sells: #{Array(shop['sells']).filter_map { |r2| ctx.world.prototype(r2)&.name }.join(', ')}" unless Array(shop["sells"]).empty?
            lines << (buys.empty? ? "Buys nothing." : "Buys: #{buys.include?('all') ? 'anything of value' : buys.join(', ')}#{"; not #{Array(shop['refuse']).join(', ')}" if shop['refuse']}.")
            lines << "Open #{shop['hours']}." if shop["hours"]
            extra = []
            extra << "consignment (#{shop['consignment']}%)" if shop["consignment"]
            extra << "special orders" if shop["orders"]
            extra << "buyback for #{(shop['buyback'].to_i / 60.0).round} minutes" if shop["buyback"].to_i.positive?
            extra << "haggling" if shop["haggle"]
            extra << "repairs" if shop["repairs"]
            extra << "wholesale prices" if shop["wholesale"]
            extra << "dynamic prices" if eco.prices.dynamic?(shop, eco.defs.region_of(ctx.room))
            lines << "Also: #{extra.join(', ')}." unless extra.empty?
            taxes = eco.taxes_for("buy", cur: cur, amount: 10_000, room: ctx.room, actor: ctx.actor, exempt: shop["tax_exempt"] == true)
            lines << "Taxes: #{taxes.map { |t| "#{t.name}#{' (included)' if t.inclusive}" }.join(', ')}." unless taxes.empty?
            ctx.reply(lines.join("\n"))
          end

          { "offer" => "offer", "accept" => "accept", "cancel" => "cancel" }.each do |verb, sub|
            r.register(verb, **opts, usage: "#{verb}#{' <item | amount>' if verb == 'offer'}",
                                     help: "In a trade: #{verb} (the same as 'trade #{sub}').") do |ctx|
              # (1.0.35) in a fight: 'cancel action', 'cancel queue'
              next Combat.run(ctx, "cancel") if verb == "cancel" && Combat.cancel_meant?(ctx)

              ctx.fail!("You aren't trading with anyone ('trade <player>' first).") unless ctx.engine.economy.trades.of(ctx.actor)
              delegate(ctx, "trade", "#{sub} #{ctx.args}".strip)
            end
          end
          r.register("bid", **opts, usage: "bid <listing> <amount>", help: "Bid at an auction (the same as 'market bid').") do |ctx|
            delegate(ctx, "market", "bid #{ctx.args}")
          end
          r.register("buyout", **opts, usage: "buyout <listing>", help: "Buy an auction outright at its buyout price.") do |ctx|
            delegate(ctx, "market", "buy #{ctx.args}")
          end
          r.register("stock", **opts, usage: "stock [<item> [price <amount>]]", help: "Your business's stock (the same as 'business stock' / 'business inventory').") do |ctx|
            delegate(ctx, "business", ctx.args.to_s.strip.empty? ? "inventory" : "stock #{ctx.args}")
          end
          r.register("price", **opts, usage: "price <number> <amount>", help: "Price an item in your business's stock.") do |ctx|
            delegate(ctx, "business", "price #{ctx.args}")
          end
          r.register("payroll", **opts, usage: "payroll [<name> <amount per period> | <name> none]",
                                help: "Your business's wages and when they are next paid; set or stop a wage.") do |ctx|
            payroll(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("warehouse", **opts,
                                  usage: "warehouse [list | store <[n] item> [for <business>] | take <number> [n] [for <business>]]",
                                  help: "Store goods safely at a warehouse (a fee per day when you take them out).") do |ctx|
            warehouse(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("shipment", aliases: %w[shipments ship], **opts,
                                 usage: "shipment [<id> | post <[n] item>[, <[n] item>...] to <room ref> fee <amount> [deposit <amount>] [hours <n>] [insure <value>] [for <player>] | cancel <id>]",
                                 help: "Send goods somewhere with a carrier, and track them.") do |ctx|
            shipment(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("freight", **opts,
                                usage: "freight [board | accept <id> [for <business>] | load <id> [into <vehicle>] | deliver <id> | abandon <id> | routes]",
                                help: "Carry other people's goods for a fee: take a shipment, load it, deliver it.") do |ctx|
            freight(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("facility", aliases: %w[facilities workshop_status], **opts, usage: "facility",
                                 help: "The production facilities here: what they make, how often, and how they are doing.") do |ctx|
            prod = ctx.engine.economy.production
            list = prod.all.select { |f| f.room_id == ctx.room.id }
            ctx.fail!("There is no production facility here.") if list.empty?
            ctx.reply(list.map do |f|
              s = prod.status(f)
              "{bwhite}#{s['name']}{x}: makes #{s['makes'].join(', ')} every #{(s['every'] / 60.0).round}m; " \
                "#{s['runs']} runs, #{s['made']} made#{"; storeroom #{s['stored']}/#{s['storage']}" if s['storage']}" \
                "#{s['busy'] ? '; working now' : ''}#{"; last held up: #{s['why']}" if s['why']}"
            end.join("\n"))
          end
        end

        def delegate(ctx, name, args)
          cmd = ctx.engine.commands.find(name) or ctx.fail!("#{name} isn't available.")
          sub = Context.new(engine: ctx.engine, session: ctx.session, actor: ctx.actor, command: cmd, verb: name, args: args.to_s.strip)
          cmd.call(sub)
        end

        def money!(ctx, text) = ctx.engine.economy.parse_money(text.to_s.strip, at: ctx.actor) || ctx.fail!("How much? (#{text})")

        def payroll(ctx)
          eco = ctx.engine.economy
          bs = eco.businesses
          b = EconomyServiceCommands.business!(ctx)
          words = ctx.argv
          if words.size >= 2
            bs.can!(b, ctx.actor, "pay")
            who = b["names"].find { |_, n| n.downcase.start_with?(words[0].downcase) }&.first or ctx.fail!("No one called #{words[0]} works here.")
            if words[1].casecmp?("none")
              b["wages"].delete(who)
            else
              b["wages"][who] = money!(ctx, words.drop(1).join(" "))[1]
            end
            bs.save!
          else
            bs.can!(b, ctx.actor, "view")
          end
          every = bs.settings["payroll_every"].to_i
          due = b["paid_at"].to_i + every - eco.wall_now
          rows = b["wages"].map { |id, w| [b["names"][id] || id, eco.fmt(b["currency"], w)] }
          ctx.reply("#{b['name']} pays every #{(every / 3600.0).round(1)}h, next in #{(due / 3600.0).round(1)}h.\n" +
                    (rows.empty? ? "No wages." : Views.table(rows, %w[who wage])))
        end

        def warehouse(ctx)
          eco = ctx.engine.economy
          lg = eco.logistics
          w = lg.warehouse_here!(ctx.actor)
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.rest(1).to_s.strip
          business = nil
          if (m = rest.match(/\A(.*?)\s+for\s+(.+)\z/i))
            rest = m[1]
            business = m[2]
          end
          owner = lg.owner_id(ctx.actor, business)
          list = lg.stored(w, owner)
          case sub
          when "", "list"
            cur = w["currency"] || eco.default_currency(ctx.room)
            rows = list.each_with_index.map do |i, n|
              [n + 1, ctx.engine.gameplay.commerce.label(i), eco.fmt(cur, lg.storage_fee(w, i, Gear::ItemData.qty(i)))]
            end
            ctx.reply("{bwhite}#{w.name}{x} (#{w['fee'].to_i.positive? ? "#{eco.fmt(cur, w['fee'])} a unit a day" : 'free'}; room for #{w['capacity'] || 1000})\n" +
                      (rows.empty? ? "You have nothing stored here." : Views.table(rows, ["#", "item", "fee so far"])))
          when "store", "put"
            item, qty = EconomyServiceCommands.carried(ctx, rest)
            part = lg.store(ctx.actor, w, item, qty: qty, business: business)
            ctx.reply("You store #{ctx.engine.gameplay.commerce.label(part)} at #{w.name}.")
          when "take", "get"
            n, qty = rest.split
            item = Views.nth(list, n) or ctx.fail!("There is no item #{n} in your space ('warehouse').")
            got, fee = lg.take(ctx.actor, w, item, qty: qty&.to_i, business: business)
            ctx.reply("You take #{ctx.engine.gameplay.commerce.label(got)}#{" and pay #{eco.fmt(w['currency'] || eco.default_currency(ctx.room), fee)}" if fee.positive?}.")
          else
            ctx.usage!
          end
        end

        def shipment(ctx)
          eco = ctx.engine.economy
          lg = eco.logistics
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.rest(1).to_s.strip
          case sub
          when "", "list"
            mine = lg.shipments.values.select { |sh| [sh["shipper"], sh["consignee"], sh["carrier"]].include?(ctx.actor.id) && !%w[delivered cancelled].include?(sh["state"]) }
            ctx.reply(mine.empty? ? "You have no shipments on the way." : mine.map { |sh| lg.describe(sh) }.join("\n"))
          when "post", "send"
            m = rest.match(/\A(.+?)\s+to\s+(\S+)\s+fee\s+(.+?)(?:\s+deposit\s+(.+?))?(?:\s+hours\s+(\d+(?:\.\d+)?))?(?:\s+insure\s+(.+?))?(?:\s+for\s+(\S+))?\z/i) or ctx.usage!
            dest = ctx.world.room(m[2]) or ctx.fail!("There is no place #{m[2]} (a room reference).")
            wh = lg.warehouse_of_room(ctx.room.id)
            space = wh ? eco.vault.items(lg.space_ref(wh, ctx.actor.id)) : []
            goods = m[1].split(",").map do |spec|
              spec = spec.strip
              qty = nil
              if (q = spec.match(/\A(\d+)\s+(.+)\z/))
                qty = q[1].to_i
                spec = q[2]
              end
              pool = ctx.actor.items.reject { |i| Gear::ItemData.reserved(i) || Gear::ItemData.worn?(i) || eco.coin_currency(i) } + space
              item = Targeting.find(pool, spec) or ctx.fail!("You don't have #{spec} (here or in your warehouse space).")
              [item, qty]
            end
            cur, fee = money!(ctx, m[3])
            dep = m[4] ? money!(ctx, m[4])[1] : 0
            ins = m[6] ? money!(ctx, m[6])[1] : 0
            to = m[7] && (ctx.world.character(m[7]) || eco.find_character(m[7]) || ctx.fail!("There is no player #{m[7]}."))
            sh = lg.post(ctx.actor, goods: goods, dest: dest, fee: fee, cur: cur.id, deposit: dep, hours: (m[5] || 24).to_f, insure: ins, consignee: to)
            ctx.reply("Shipment #{sh['id']} posted: #{lg.describe(sh)}#{" (insurance #{eco.fmt(cur.id, sh['premium'])})" if sh['premium'].positive?}.")
          when "cancel"
            sh = lg.cancel(ctx.actor, rest)
            ctx.reply("Shipment #{sh['id']} #{sh['state']}.")
          else
            sh = lg.shipment!(sub)
            ctx.fail!("That isn't your shipment.") unless [sh["shipper"], sh["consignee"], sh["carrier"]].include?(ctx.actor.id)
            eco.gmcp(ctx.actor, "Economy.Shipment", lg.status(sh))
            ctx.reply(lg.describe(sh))
          end
        end

        def freight(ctx)
          eco = ctx.engine.economy
          lg = eco.logistics
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.rest(1).to_s.strip
          case sub
          when "", "board"
            list = lg.board(ctx.actor)
            ctx.reply(list.empty? ? "No shipments are waiting for a carrier." :
                      list.first(40).map { |sh| "#{lg.describe(sh)}; from #{ctx.world.room(sh['origin'])&.name}" }.join("\n"))
          when "accept", "take"
            id, business = rest.split(/\s+for\s+/i, 2)
            sh = lg.accept(ctx.actor, id.to_s.strip, business: business)
            ctx.reply("You will carry #{sh['id']} to #{sh['dest_name']}#{" for #{eco.businesses.get(sh['business'])&.[]('name')}" if sh['business']}. " \
                      "Load it at #{ctx.world.room(sh['origin'])&.name} ('freight load #{sh['id']}').")
          when "load"
            id, vname = rest.split(/\s+into\s+/i, 2)
            v = vname && (Targeting.find(ctx.room.contents.select { |e| e.is_a?(Vehicle) }, vname) || ctx.fail!("You don't see #{vname} here."))
            sh = lg.load(ctx.actor, id.to_s.strip, vehicle: v)
            ctx.reply("You load shipment #{sh['id']}#{" into #{v.name}" if v}. Deliver it at #{sh['dest_name']}.")
          when "deliver", "unload"
            sh = lg.deliver(ctx.actor, rest)
            ctx.reply("Shipment #{sh['id']} delivered; you are paid #{eco.fmt(sh['cur'], sh['fee'])}.")
          when "abandon", "drop"
            sh = lg.cancel(ctx.actor, rest)
            ctx.reply("You give up shipment #{sh['id']} (#{sh['state']}).")
          when "routes", "caravans"
            routes = eco.defs.all(:route).values
            ctx.fail!("There are no trade routes.") if routes.empty?
            place = ->(id) { ctx.engine.gameplay.index.get("shop", id)&.name || ctx.world.room(id)&.name || "a place far off" }
            ctx.reply(routes.map do |rt|
              c = lg.caravans[rt.id] || {}
              en_route = Array(c["trips"]).map { |t| "#{t['goods'].map { |p, n| "#{n} #{ctx.world.prototype(p)&.name || p}" }.join(', ')} (in #{((t['arrives'] - eco.wall_now) / 60.0).ceil}m)" }
              "#{rt.name} (#{rt['method'] || 'caravan'}): #{place.(rt['from'])} to #{place.(rt['to'])}#{"; on the way: #{en_route.join('; ')}" unless en_route.empty?}"
            end.join("\n"))
          else
            ctx.usage!
          end
        end
      end
    end
  end
end
