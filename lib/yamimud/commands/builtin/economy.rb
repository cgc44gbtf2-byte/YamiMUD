# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Money commands (Economy::System). They work in every world: without
      # economy definitions there is one implicit currency (world.currency,
      # "coins" by default) carried in the purse, as before 0.20.
      #
      # "transfer" stays the staff command that moves players; players move
      # money with "pay" (to someone) and "bank transfer" (from an account).
      module EconomyCommands
        module_function

        def register(r)
          opts = { category: "economy" }

          r.register("wallet", aliases: %w[balance money purse], **opts, usage: "wallet",
                               help: "Show the money you carry (purse and coins) and your accounts.") do |ctx|
            eco = ctx.engine.economy
            w = eco.wallet_of(ctx.actor)
            lines = [w.empty? ? "You have no money." : "You have #{w.sort.map { |c, n| eco.fmt(c, n) }.join(', ')}."]
            accts = eco.accounts_of(ctx.actor)
            unless accts.empty?
              lines << "Accounts:"
              accts.each { |a| lines << "  #{account_line(eco, a)}" }
            end
            ctx.reply(lines.join("\n"))
          end

          r.register("currencies", **opts, usage: "currencies",
                                   help: "The currencies of this world, their coins and what they are worth here.") do |ctx|
            eco = ctx.engine.economy
            list = eco.defs.currencies
            list = [eco.currency(eco.default_currency)] if list.empty?
            region = eco.defs.region_of(ctx.room)
            base = list.first
            rows = list.map do |c|
              small = c.denoms.min_by(&:value)
              coins = c.denoms.map { |d| d.equal?(small) ? d.name : "#{d.name} = #{d.value} #{small.plural}" }.join(", ")
              rate = c.equal?(base) ? "-" : eco.fmt(base.id, (eco.defs.rate(c.id, base.id, region: region) * (c.denoms.first&.value || 10**c.decimals)).floor)
              [c.name, c.representation, coins.empty? ? (c.decimals.positive? ? "#{c.decimals} decimals" : "-") : coins, rate]
            end
            head = region ? "Prices here follow #{region.name}.\n" : ""
            ctx.reply(head + Views.table(rows, ["currency", "kind", "units", "worth (#{base.plural})"]))
          end

          r.register("exchange", **opts, usage: "exchange <amount> for <currency>",
                                 help: "Exchange money for another currency, at a bank that does it (or anywhere the world allows).") do |ctx|
            m = ctx.args.match(/\A(.+?)\s+(?:for|to|into)\s+(\S+)\z/i) or ctx.usage!
            eco = ctx.engine.economy
            cur, amount = eco.parse_money(m[1], at: ctx.actor) || ctx.fail!("How much of what? e.g. exchange 5 gold for credits")
            to = eco.defs.currency_word(m[2]) || (eco.defs.defined_currency?(m[2]) && eco.currency(m[2])) || ctx.fail!("There is no currency called #{m[2]}.")
            bank = eco.banks_here(ctx.actor).find { |b| b["exchange"] }
            ctx.fail!("Find a bank or money changer for that.") unless bank || eco.policy("exchange")["anywhere"]
            got = guarded(ctx) { eco.exchange(ctx.actor, cur.id, amount, to.id, bank: bank) }
            ctx.reply("You exchange #{cur.format(amount)} for #{to.format(got)}.")
          end

          r.register("deposit", **opts, usage: "deposit <amount> [into <account>]",
                                help: "Put money into your bank account (at a bank).") do |ctx|
            eco = ctx.engine.economy
            m = ctx.args.match(/\A(.+?)(?:\s+(?:into|in|to)\s+(.+))?\z/i) or ctx.usage!
            cur, amount = eco.parse_money(m[1], at: ctx.actor) || ctx.usage!
            bank = guarded(ctx) { eco.pick_bank(ctx.actor) }
            acct = guarded(ctx) { eco.account_for(ctx.actor, bank, m[2]) }
            n = guarded(ctx) { eco.deposit(ctx.actor, acct, cur.id, amount) }
            ctx.reply("You deposit #{cur.format(amount)}#{" (#{cur.format(amount - n)} fee)" if n < amount}. #{account_line(eco, acct)}")
          end

          r.register("withdraw", **opts, usage: "withdraw <amount> [from <account>]",
                                 help: "Take money out of your bank account (at a bank).") do |ctx|
            eco = ctx.engine.economy
            m = ctx.args.match(/\A(.+?)(?:\s+from\s+(.+))?\z/i) or ctx.usage!
            cur, amount = eco.parse_money(m[1], at: ctx.actor) || ctx.usage!
            bank = guarded(ctx) { eco.pick_bank(ctx.actor) }
            acct = guarded(ctx) { eco.account_for(ctx.actor, bank, m[2]) }
            guarded(ctx) { eco.withdraw(ctx.actor, acct, cur.id, amount) }
            ctx.reply("You withdraw #{cur.format(amount)}. #{account_line(eco, acct)}")
          end

          r.register("pay", **opts, usage: "pay <someone> <amount> | pay <amount> to <someone>",
                            help: "Pay someone here; digital money can reach anyone, even players who are away.") do |ctx|
            eco = ctx.engine.economy
            m = ctx.args.match(/\A(.+?)\s+to\s+(\S+)\z/i)
            who, what = m ? [m[2], m[1]] : [ctx.arg(0), ctx.rest(1)]
            ctx.usage! if who.to_s.empty? || what.to_s.empty?
            cur, amount = eco.parse_money(what, at: ctx.actor) || ctx.fail!("How much? e.g. pay Bram 5 gold")
            ctx.fail!("The world doesn't allow payments between players.") if eco.policy("player_transfers") == false || cur.transfer["players"] == false
            target = Targeting.find(ctx.room.actors.reject { |a| a.equal?(ctx.actor) }, who)
            unless target
              ctx.fail!("#{who.capitalize} isn't here; coins have to be handed over.") unless cur.digital? || cur.counter? && cur.transfer["remote"] == true
              target = guarded(ctx) { eco.find_character(who) } or ctx.fail!("There is no one called #{who}.")
            end
            ctx.fail!("Pay yourself?") if target.equal?(ctx.actor) || target.id == ctx.actor.id
            guarded(ctx) do
              eco.pay(from: ctx.actor, to: target, cur: cur.id, amount: amount, type: "transfer", by: ctx.actor,
                      meta: { "to" => target.name })
            end
            ctx.reply("You pay #{target.name} #{cur.format(amount)}.")
            if target.respond_to?(:session) && target.session && target.world
              target.send_text("#{ctx.actor.name} pays you #{cur.format(amount)}.")
            else
              eco.ledger.notify(eco.wallet_id(target), "#{ctx.actor.name} paid you #{cur.format(amount)}.")
            end
            ctx.engine.events.publish(:economy_paid, actor: ctx.actor, target: target, currency: cur.id, amount: amount)
          end

          r.register("transactions", aliases: %w[statement], **opts, usage: "transactions [account] [count]",
                                     help: "Your recent transactions (purse, or a bank account).") do |ctx|
            eco = ctx.engine.economy
            n = (ctx.argv.last.to_s.match?(/\A\d+\z/) ? ctx.argv.last.to_i : 15).clamp(1, 50)
            name = ctx.argv.reject { |a| a.match?(/\A\d+\z/) }.join(" ")
            acct = if name.empty? || %w[wallet purse].include?(name.downcase)
                     eco.ledger.account(eco.wallet_id(ctx.actor))
                   else
                     guarded(ctx) { eco.account_for(ctx.actor, nil, name) }
                   end
            ctx.fail!("Nothing yet.") unless acct
            list = eco.ledger.history(acct["id"], limit: n)
            ctx.fail!("No transactions yet.") if list.empty?
            rows = list.map { |t| tx_row(eco, t, acct["id"]) }
            ctx.reply("#{acct['name'] || 'Your purse'}:\n" + Views.table(rows, %w[id when what amount]))
          end

          r.register("bank", **opts, usage: "bank [accounts | open [joint|business] [name] | close <account> | share <account> <player> [view,deposit,withdraw,manage] | unshare <account> <player> | transfer <amount> from <account> to <account|player> | loans | borrow <loan> pledging <goods | money | vehicle <name> | business <name>>[, ...] | pledge <loan> <...> | release <loan> <thing | amount> | repay <loan> <amount>]",
                             help: "Banking: your accounts here, opening, sharing and closing accounts, transfers.") do |ctx|
            eco = ctx.engine.economy
            sub = ctx.arg(0).to_s.downcase
            case sub
            when "", "accounts", "list"
              here = eco.banks_here(ctx.actor)
              accts = eco.accounts_of(ctx.actor)
              lines = []
              lines << (here.empty? ? "There is no bank here." : "Here: #{here.map(&:name).join(', ')}.")
              accts.each { |a| eco.accrue(a) }
              lines << (accts.empty? ? "You have no accounts ('bank open' at a bank)." : "Your accounts:")
              accts.each { |a| lines << "  #{account_line(eco, a)}" }
              ctx.reply(lines.join("\n"))
            when "open"
              bank = guarded(ctx) { eco.pick_bank(ctx.actor) }
              kind = %w[joint business].include?(ctx.arg(1).to_s.downcase) ? ctx.arg(1).downcase : "personal"
              name = kind == "personal" ? nil : ctx.rest(2).strip.then { |s| s.empty? ? nil : s[0, 60] }
              a = guarded(ctx) { eco.open_account(ctx.actor, bank, kind: kind, name: name) }
              ctx.reply("You open #{a['name']} (#{a['id']}).")
            when "close"
              acct = guarded(ctx) { eco.account_for(ctx.actor, nil, ctx.rest(1)) }
              ctx.fail!("Only its owner can close it.") unless acct["owner"] == ctx.actor.id
              ctx.fail!("#{acct['name']} isn't a bank account; it closes by itself when what it holds for is over.") unless eco.bank_account?(acct)
              eco.accrue(acct)
              ctx.fail!("Withdraw everything first.") unless acct["bal"].empty?
              guarded(ctx) { eco.ledger.close(acct["id"]) }
              ctx.reply("You close #{acct['name']}.")
            when "share", "unshare"
              acct = guarded(ctx) { eco.account_for(ctx.actor, nil, ctx.arg(1).to_s) }
              ctx.fail!("Only its owner or a manager can do that.") unless eco.can?(ctx.actor, acct, "manage")
              who = guarded(ctx) { eco.find_character(ctx.arg(2).to_s) } or ctx.fail!("There is no one called #{ctx.arg(2)}.")
              if sub == "share"
                perms = ctx.arg(3).to_s.split(",").map(&:strip).reject(&:empty?)
                perms = %w[view deposit] if perms.empty?
                bad = perms - Economy::Banking::PERMS
                ctx.fail!("Permissions are #{Economy::Banking::PERMS.join(', ')}.") unless bad.empty?
                (acct["users"] ||= {})[who.id] = perms
                eco.ledger.dirty(acct["id"])
                eco.ledger.notify(eco.wallet_id(who), "#{ctx.actor.name} shared #{acct['name']} with you (#{perms.join(', ')}).")
                ctx.reply("#{who.name} may now #{perms.join(', ')} on #{acct['name']}.")
              else
                (acct["users"] || {}).delete(who.id)
                acct.delete("users") if acct["users"]&.empty?
                eco.ledger.dirty(acct["id"])
                ctx.reply("#{who.name} no longer has access to #{acct['name']}.")
              end
              Log.audit("BANK #{sub} #{acct['id']} #{who.name} by #{ctx.actor.name}")
            when "loans"
              list = eco.businesses.loans_of(ctx.actor).reject { |_, l| %w[expired withdrawn].include?(l["state"]) }
              ctx.fail!("You have no loans.") if list.empty?
              rows = list.map do |b, l|
                [l["id"], b["name"], eco.fmt(l["cur"], l["principal"]), "#{eco.fmt(l['cur'], l['repaid'])} of #{eco.fmt(l['cur'], l['owed'])}", l["state"],
                 l["state"] == "active" ? "#{((l['due'] - eco.wall_now) / 86_400.0).round(1)}d" : (l["state"] == "offered" ? "'bank borrow #{l['id']} pledging ...'" : ""),
                 EconomyServiceCommands.pledge_text(eco, l)]
              end
              ctx.reply(Views.table(rows, %w[loan bank amount repaid state due collateral]))
            when "borrow"
              lid = ctx.arg(1).to_s
              m = ctx.rest(2).to_s.match(/\A(?:pledging|against|with)\s+(.+)\z/i)
              ctx.fail!("Loans are secured: 'bank borrow #{lid} pledging <goods or money>[, ...]' ('bank loans' shows what each needs).") unless m
              goods, money, vehicles, firms = EconomyCommands.parse_pledge(ctx, eco, m[1])
              b, l = guarded(ctx) { eco.businesses.borrow(ctx.actor, lid, goods: goods, money: money, vehicles: vehicles, businesses: firms) }
              ctx.reply("You pledge #{EconomyServiceCommands.pledge_text(eco, l)} and borrow #{eco.fmt(l['cur'], l['principal'])} from #{b['name']}: " \
                        "#{eco.fmt(l['cur'], l['owed'])} to repay within #{l['days'].round(1)} days ('bank repay #{l['id']} <amount>' there). " \
                        "Repaid, your collateral comes back; unpaid, the bank keeps it.")
            when "pledge" # more collateral for an active loan
              lid = ctx.arg(1).to_s
              list = ctx.rest(2).to_s.sub(/\A(?:pledging|with)\s+/i, "")
              ctx.fail!("bank pledge <loan> <goods | money | vehicle <name> | business <name>>[, ...]") if list.strip.empty?
              goods, money, vehicles, firms = EconomyCommands.parse_pledge(ctx, eco, list)
              b, l, worth = guarded(ctx) { eco.businesses.add_pledge(ctx.actor, lid, goods: goods, money: money, vehicles: vehicles, businesses: firms) }
              ctx.reply("You pledge #{eco.fmt(l['cur'], worth)} more to loan #{l['id']} from #{b['name']}: its collateral is worth " \
                        "#{eco.fmt(l['cur'], eco.businesses.collateral_now(b, l))} of #{eco.fmt(l['cur'], eco.businesses.required_collateral(l))} needed.")
            when "release" # collateral back, if what is left is enough
              lid = ctx.arg(1).to_s
              b, l = eco.businesses.loan_for(ctx.actor, lid)
              what = EconomyCommands.pledged_thing(ctx, eco, l, ctx.rest(2).to_s)
              kind, entry, value = guarded(ctx) { eco.businesses.release_part(ctx.actor, b, l, what) }
              ctx.reply("You take back #{kind == :money ? eco.fmt(l['cur'], value) : entry[1]} from loan #{l['id']}" \
                        "#{"; collect it here ('collect')" if kind == :item || kind == :money}. What is left is worth " \
                        "#{eco.fmt(l['cur'], eco.businesses.collateral_now(b, l))} of #{eco.fmt(l['cur'], eco.businesses.required_collateral(l))} needed.")
            when "repay"
              cur_amt = ctx.rest(2).to_s
              b, l, = eco.businesses.loan_for(ctx.actor, ctx.arg(1).to_s)
              c, n = eco.parse_money(cur_amt, default: l["cur"], at: ctx.actor) || ctx.fail!("How much? ('bank repay #{l['id']} 5 gold')")
              # (a loan is repaid in its own currency: '5 credits' is never read as 5 of something else)
              ctx.fail!("Loan #{l['id']} is repaid in #{eco.currency(l['cur']).plural}, not #{c.plural}.") unless c.id == l["cur"]
              _, l, paid = guarded(ctx) { eco.businesses.repay(ctx.actor, l["id"], n, cur: c.id) }
              ctx.reply("You repay #{eco.fmt(l['cur'], paid)} to #{b['name']}#{l['state'] == 'repaid' ? '; the loan is paid off' : "; #{eco.fmt(l['cur'], l['owed'] - l['repaid'])} to go"}.")
            when "transfer"
              m = ctx.rest(1).match(/\A(.+?)\s+from\s+(.+?)\s+to\s+(.+)\z/i) or ctx.fail!("Usage: bank transfer <amount> from <account> to <account|player>")
              cur, amount = eco.parse_money(m[1], at: ctx.actor) || ctx.fail!("How much?")
              acct = guarded(ctx) { eco.account_for(ctx.actor, nil, m[2]) }
              target = eco.ledger.exist?(m[3]) ? m[3] : m[3].strip
              bank = eco.bank_def(acct["bank"])
              ctx.fail!("You need to be at #{bank.name} for that.") if bank && !eco.remote_bank?(bank) && !eco.banks_here(ctx.actor).include?(bank)
              _, label = guarded(ctx) { eco.bank_transfer(ctx.actor, acct, target, cur.id, amount) }
              ctx.reply("You transfer #{cur.format(amount)} from #{acct['name']} to #{label}.")
            else
              ctx.usage!
            end
          end

          register_staff(r)
        end

        # -- staff ----------------------------------------------------------------------

        def register_staff(r)
          r.register("trade", category: "economy", usage: "trade [<player> | offer <item | n item | amount | vehicle <name> | business <name>> | remove <number | amount> | look <number> | accept | cancel]",
                                help: "Trade safely with another player: both offers are reserved until you both accept.") do |ctx|
            eco = ctx.engine.economy
            tr = eco.trades
            sub = ctx.arg(0).to_s.downcase
            rest = ctx.rest(1).to_s.strip
            case sub
            when ""
              ctx.reply(tr.show(ctx.actor))
            when "offer", "add", "give"
              ctx.fail!("Offer what?") if rest.empty?
              if (m = rest.match(/\Abusiness\s+(.+)\z/i))
                b = eco.businesses.find(m[1]) or ctx.fail!("There is no business called #{m[1]}.")
                tr.offer_business(ctx.actor, b)
                next ctx.reply("You offer #{b['name']}.")
              end
              if (m = rest.match(/\Avehicle\s+(.+)\z/i))
                v = Targeting.find(ctx.room.contents.select { |e| e.is_a?(Vehicle) }, m[1]) or ctx.fail!("You don't see that vehicle here.")
                tr.offer_vehicle(ctx.actor, v)
                next ctx.reply("You offer #{v.name}.")
              end
              qty = nil
              spec = rest
              if (m = rest.match(/\A(\d+)\s+(\D.*)\z/)) && !eco.parse_money(rest, at: ctx.actor)
                qty = m[1].to_i
                spec = m[2]
              end
              item = Targeting.find(ctx.actor.items.reject { |i| Gear::ItemData.reserved(i) || Gear::ItemData.worn?(i) }, spec)
              if item
                part = tr.offer_item(ctx.actor, item, qty)
                ctx.reply("You offer #{tr.label(part)}.")
              elsif (money = eco.parse_money(rest, at: ctx.actor))
                cur, amount = money
                tr.offer_money(ctx.actor, cur.id, amount)
                ctx.reply("You offer #{cur.format(amount)}.")
              else
                ctx.fail!("You aren't carrying that.")
              end
            when "remove", "take", "withdraw"
              tr.remove(ctx.actor, rest)
              ctx.reply("Taken back.")
            when "look", "inspect", "examine"
              ctx.reply(tr.look(ctx.actor, rest))
            when "accept", "agree", "ok"
              who = tr.of(ctx.actor)&.other(ctx.actor)
              ctx.reply("You accept; waiting for #{who.name}.") if tr.accept(ctx.actor) == :waiting
            when "cancel", "stop", "decline"
              t = tr.of(ctx.actor) or ctx.fail!("You aren't trading.")
              tr.cancel(t, nil, by: ctx.actor)
            else
              target = Targeting.find(ctx.room.actors.reject { |a| a.equal?(ctx.actor) }, ctx.args) or ctx.fail!("They aren't here.")
              ctx.reply("You offer to trade with #{target.name}.") if tr.invite(ctx.actor, target) == :invited
            end
          rescue ValidationError => e
            ctx.fail!(e.message)
          end

          r.register("ledger", capability: "admin", category: "admin",
                               usage: "ledger <supply [cur] | account <id|player> | tx <id> | history <id|player> [n] | audit | coins | orphans | issue <player|account> <amount> <reason> | remove <player|account> <amount> <reason> | freeze <id|player> [reason] | unfreeze <id|player> | correct <from> <to> <amount> <reason> | treasury [id] | prices <shop> | shortage <region> <item|category:c|*> <factor> [hours] | escrow [player|ref] | anomalies [hours] [amount] | duplicates | reconcile | market | facilities | shipments | stats>",
                               help: "Inspect and correct the economy's ledger. Every change is a recorded, audited transaction.") do |ctx|
            eco = ctx.engine.economy
            led = eco.ledger
            sub = ctx.arg(0).to_s.downcase
            case sub
            when "supply", ""
              curs = ctx.arg(1) ? [eco.currency(ctx.arg(1)).id] : led.currencies_in_use
              rows = curs.map do |c|
                s = led.supply(c)
                [c, eco.fmt(c, s["issued"]), eco.fmt(c, s["destroyed"]), eco.fmt(c, s["circulating"]), eco.fmt(c, s["physical"]), s["transactions"]]
              end
              ctx.reply(rows.empty? ? "No money exists yet." : Views.table(rows, %w[currency issued destroyed circulating in_coins transactions]))
            when "account"
              a = staff_account(ctx, eco, ctx.rest(1))
              eco.accrue(a)
              lines = ["#{a['id']}  #{a['kind']}  #{a['name']}", "owner: #{a['owner'] || '-'}#{"  bank: #{a['bank']}" if a['bank']}"]
              lines << "balance: #{a['bal'].map { |c, n| eco.fmt(c, n) }.join(', ').then { |s| s.empty? ? 'nothing' : s }}"
              lines << "held: #{a['held'].map { |c, n| eco.fmt(c, n) }.join(', ')}" unless a["held"].empty?
              a["holds"].each { |hid, h| lines << "  hold #{hid}: #{eco.fmt(h['cur'], h['amount'])} for #{h['purpose']} #{h['ref']}" }
              lines << "FROZEN by #{a['frozen']['by']}: #{a['frozen']['reason']}" if a["frozen"]
              lines << "users: #{a['users'].map { |u, p| "#{u} (#{p.join(',')})" }.join(', ')}" if a["users"]
              ctx.reply(lines.join("\n"))
            when "tx"
              t = led.transaction(ctx.arg(1).to_s) or ctx.fail!("No transaction #{ctx.arg(1)} in the live history.")
              ctx.reply(JSON.pretty_generate(t))
            when "history"
              a = staff_account(ctx, eco, ctx.arg(1).to_s)
              n = (ctx.arg(2) || 20).to_i.clamp(1, 200)
              rows = led.history(a["id"], limit: n).map { |t| tx_row(eco, t, a["id"]) }
              ctx.reply(rows.empty? ? "No transactions." : Views.table(rows, %w[id when what amount]))
            when "audit"
              probs = led.audit + eco.coin_audit
              Log.audit("LEDGER audit by #{ctx.actor.name}: #{probs.size} problem(s)")
              ctx.reply(probs.empty? ? "Ledger sound: every transaction balanced, no negative balance, holds agree, coins agree." :
                                       "#{probs.size} problem(s):\n" + probs.first(50).map { |p| "  #{p}" }.join("\n"))
            when "coins"
              ctx.reply(eco.coin_audit.then { |p| p.empty? ? "Coins in the world agree with the ledger's cash account." : p.join("\n") })
            when "orphans"
              list = eco.orphaned_holds
              ctx.reply(list.empty? ? "No orphaned holds or escrow." : list.map { |x| "  #{x}" }.join("\n"))
            when "issue", "remove"
              # "<who> 5 gold 3 silver for a refund": the longest run of words
              # that reads as money is the amount, the rest the reason.
              who, *words = ctx.rest(1).split
              ctx.usage! if who.nil? || words.empty?
              cur = amount = nil
              cut = words.size.downto(1).find { |k| (cur, amount = eco.parse_money(words.first(k).join(" "), at: ctx.actor)) && cur }
              ctx.fail!("How much?") unless cut
              reason = words.drop(cut).join(" ").sub(/\A(?:because|for|:)\s*/i, "")
              reason = (reason.empty? ? "admin" : reason)[0, 120]
              m = [nil, who]
              holder = staff_holder(ctx, eco, m[1])
              guarded(ctx) do
                if sub == "issue"
                  eco.issue(to: holder, cur: cur.id, amount: amount, source: "admin", by: ctx.actor, force: true, meta: { "reason" => reason })
                else
                  eco.destroy(from: holder, cur: cur.id, amount: amount, sink: "admin", by: ctx.actor, meta: { "reason" => reason })
                end
              end
              Log.audit("LEDGER #{sub} #{cur.format(amount)} #{sub == 'issue' ? 'to' : 'from'} #{m[1]} by #{ctx.actor.name}: #{reason}")
              ctx.reply("#{sub == 'issue' ? 'Issued' : 'Removed'} #{cur.format(amount)} (#{reason}).")
            when "freeze", "unfreeze"
              a = staff_account(ctx, eco, ctx.arg(1).to_s)
              if sub == "freeze"
                led.freeze!(a["id"], by: ctx.actor.name, reason: ctx.rest(2).strip)
              else
                led.unfreeze!(a["id"])
              end
              Log.audit("LEDGER #{sub} #{a['id']} by #{ctx.actor.name}: #{ctx.rest(2).strip}")
              ctx.reply("#{a['name'] || a['id']} #{sub == 'freeze' ? 'frozen' : 'unfrozen'}.")
            when "correct"
              m = ctx.rest(1).match(/\A(\S+)\s+(\S+)\s+(.+?)\s+(?:because|for)\s+(.+)\z/i) or
                ctx.fail!("Usage: ledger correct <from> <to> <amount> because <reason>")
              cur, amount = eco.parse_money(m[3], at: ctx.actor) || ctx.fail!("How much?")
              from = staff_account(ctx, eco, m[1])
              to = staff_account(ctx, eco, m[2])
              tx = guarded(ctx) do
                led.transact(legs: [[from["id"], cur.id, -amount], [to["id"], cur.id, amount]], type: "correction",
                             by: "staff:#{ctx.actor.name}", meta: { "reason" => m[4][0, 200] }, force: true)
              end
              Log.audit("LEDGER correction #{tx['id']} #{cur.format(amount)} #{from['id']} -> #{to['id']} by #{ctx.actor.name}: #{m[4]}")
              ctx.reply("Corrected (#{tx['id']}).")
            when "treasury", "treasuries"
              list = led.accounts.values.select { |a| a["kind"] == "treasury" }
              list = list.select { |a| a["id"] == "t:#{ctx.arg(1)}" } if ctx.arg(1)
              ctx.reply(list.empty? ? "No treasury has received anything yet." :
                        list.map { |a| "#{a['id']}: #{a['bal'].map { |c, n| eco.fmt(c, n) }.join(', ').then { |x| x.empty? ? 'empty' : x }}" }.join("\n"))
            when "prices"
              shop = ctx.engine.gameplay&.index&.get("shop", ctx.arg(1).to_s) or ctx.fail!("No shop #{ctx.arg(1)}.")
              room = ctx.engine.gameplay.commerce.home_room(shop) || ctx.room
              region = eco.defs.region_of(room)
              set = eco.prices.settings(shop, region)
              rows = Array(shop["sells"]).filter_map do |ref|
                proto = ctx.world.prototype(ref) or next
                e = eco.prices.entries["#{shop.key}|#{ref}"] || {}
                [ref, eco.fmt(eco.shop_currency(shop, room), eco.unit_price(shop, room, nil, proto: proto, side: :buy).first),
                 Rational(e["i"] || "1").round(4).to_f, eco.region_factor(region, proto).round(4).to_f, e["b"].to_i, e["s"].to_i]
              end
              ctx.reply("#{shop.name}: pricing #{set['mode']}, every #{set['interval']}s, factor #{set['min'].to_f}..#{set['max'].to_f}, " \
                        "step <= #{(set['max_move'] * 100).to_f}%\n" + Views.table(rows, %w[item price index region bought sold]))
            when "shortage"
              region = eco.defs.find(:region, ctx.arg(1).to_s) or ctx.fail!("No economic region #{ctx.arg(1)}.")
              key = ctx.arg(2) or ctx.usage!
              hours = ctx.arg(4)&.to_f
              guarded(ctx) { eco.prices.set_shortage(region.id, key, ctx.arg(3) || "1", seconds: hours && (hours * 3600).round) }
              Log.audit("LEDGER shortage #{region.id} #{key} x#{ctx.arg(3)} #{hours}h by #{ctx.actor.name}")
              ctx.reply("#{region.name}: #{key} prices x#{ctx.arg(3) || 1}#{" for #{hours} hours" if hours}.")
            when "escrow"
              who = ctx.arg(1)
              ch = who && (ctx.world.character(who) || eco.find_character(who))
              accts = led.accounts.values.select { |a| a["kind"] == "escrow" && !a["bal"].values.all?(&:zero?) }
              accts = accts.select { |a| ch ? a["owner"] == ch.id : (who.nil? || a["id"].include?(who)) }
              items = eco.vault.records.select { |_, r| ch ? r["owner"] == ch.id || r["ref"].end_with?(":#{ch.id}") : (who.nil? || r["ref"].include?(who)) }
              lines = accts.first(60).map { |a| "  #{a['id']}: #{a['bal'].map { |c, n| eco.fmt(c, n) }.join(', ')}" }
              lines += items.first(60).map { |id, r| "  #{ctx.world.find(id)&.name || '(gone)'} #{id} for #{r['ref']}" }
              holds = led.accounts.values.flat_map { |a| a["holds"].map { |hid, h| "  #{a['id']} hold #{hid}: #{eco.fmt(h['cur'], h['amount'])} for #{h['purpose']} #{h['ref']}" } }
              ctx.reply(["Escrow accounts: #{accts.size}, escrowed items: #{items.size}, holds: #{holds.size}", *lines, *holds.first(40)].join("\n"))
            when "anomalies"
              hours = (ctx.arg(1) || 24).to_f
              big = ctx.arg(2)&.to_i || 0
              ctx.reply(Economy::Audit.anomalies(eco, hours: hours, threshold: big).then { |l| l.empty? ? "Nothing unusual in the last #{hours}h." : l.first(50).join("\n") })
            when "duplicates"
              d = Economy::Audit.duplicates(eco)
              ctx.reply(d.empty? ? "No item exists twice (world, players away, escrow)." : d.first(50).join("\n"))
            when "reconcile"
              out = Economy::Audit.reconcile(eco)
              Log.audit("LEDGER reconcile by #{ctx.actor.name}: #{out[:problems].size} problem(s)")
              ctx.reply(out[:problems].empty? ? "Reconciled: #{out[:summary]}. Everything agrees." : "#{out[:summary]}\n#{out[:problems].first(50).map { |p| "  #{p}" }.join("\n")}")
            when "market", "markets"
              mk = eco.markets
              open = mk.listings.values.group_by { |l| l["kind"] }.transform_values(&:size)
              recent = mk.history.last(15).map { |h| "  #{h['id']} #{h['state']}: #{h['name']} #{h['seller_name']}#{" -> #{h['buyer_name'] || h['bidder_name']}" if h['buyer_name'] || h['bidder_name']}" }
              ctx.reply(["Open listings: #{open.empty? ? 'none' : open.map { |k, n| "#{n} #{k}" }.join(', ')}", "Recently closed:", *recent].join("\n"))
            when "facilities"
              prod = eco.production
              ctx.reply(prod.all.map { |f| s = prod.status(f); "#{s['id']}: #{s['makes'].join(',')} runs=#{s['runs']} made=#{s['made']} skipped=#{s['skipped']}#{" (#{s['why']})" if s['why']}" }.then { |l| l.empty? ? "No facilities." : l.join("\n") })
            when "shipments"
              lg = eco.logistics
              act = lg.shipments.values.select { |sh| %w[posted accepted transit].include?(sh["state"]) }
              ctx.reply(act.empty? ? "No shipments under way." : act.map { |sh| lg.describe(sh) }.join("\n"))
            when "stats"
              extra = { "trades_open" => eco.trades.size, "price_entries" => eco.prices.entries.size }.merge(eco.trades.stats.transform_keys { |k| "trades_#{k}" })
              ctx.reply(eco.stats.merge(led.stats).merge(extra).map { |k, v| "#{k}=#{v}" }.join(" ") + " accounts=#{led.accounts.size} seq=#{led.seq}")
            else
              ctx.usage!
            end
          end
        end

        # -- helpers ----------------------------------------------------------------------

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        # "sword, 3 gold, vehicle jeep, business Bram's Goods" -> [goods, money, vehicles, businesses]
        def parse_pledge(ctx, eco, text)
          goods = []
          money = []
          vehicles = []
          firms = []
          text.split(/\s*,\s*|\s+and\s+/i).each do |part|
            if (vm = part.match(/\A(?:vehicle|ship|mount)\s+(.+)\z/i))
              v = Targeting.find(ctx.room.contents.grep(Vehicle), vm[1]) or ctx.fail!("There is no #{vm[1]} here.")
              vehicles << v
            elsif (bm = part.match(/\A(?:business|biz)\s+(.+)\z/i))
              firms << (eco.businesses.find(bm[1]) || ctx.fail!("There is no business called #{bm[1]}."))
            elsif part.match?(/\d/) && (pm = eco.parse_money(part, at: ctx.actor)) &&
                  ctx.actor.items.none? { |i| i.matches?(part.sub(/\A\d+\s+/, "")) && !eco.coin_currency(i) }
              money << [pm[0].id, pm[1]]
            else
              item = Targeting.find(ctx.actor.items.reject { |i| eco.coin_currency(i) }, part) or ctx.fail!("You aren't carrying #{part}.")
              ctx.fail!("Pledge #{item.name} once.") if goods.include?(item)
              goods << item
            end
          end
          [goods, money, vehicles, firms]
        end

        # A pledged thing named by a player: "sword", "vehicle jeep", "business X", or an amount ("3 gold").
        def pledged_thing(ctx, eco, l, text)
          text = text.to_s.strip
          ctx.fail!("Take back what? ('bank loans' lists the collateral)") if text.empty?
          pl = l["pledge"] || {}
          if (vm = text.match(/\A(?:vehicle|ship|mount)\s+(.+)\z/i))
            e = Array(pl["vehicles"]).find { |id, name, _| (v = ctx.world.find(id)) ? v.matches?(vm[1]) : name.downcase.include?(vm[1].downcase) }
            return e ? e[0] : ctx.fail!("Loan #{l['id']} holds no #{vm[1]}.")
          end
          if (bm = text.match(/\A(?:business|biz)\s+(.+)\z/i))
            e = Array(pl["businesses"]).find { |_, name, _| name.casecmp?(bm[1]) }
            return e ? e[0] : ctx.fail!("Loan #{l['id']} holds no business called #{bm[1]}.")
          end
          if text.match?(/\d/) && (pm = eco.parse_money(text, default: l["cur"], at: ctx.actor))
            ctx.fail!("Loan #{l['id']}'s collateral money is in #{eco.currency(l['cur']).plural}.") unless pm[0].id == l["cur"]
            return [:money, pm[1]]
          end
          items = Array(pl["items"]).filter_map { |id, *| ctx.world.find(id) }
          (i = Targeting.find(items, text)) ? i.id : ctx.fail!("Loan #{l['id']} holds no #{text}.")
        end

        def account_line(eco, a)
          bal = a["bal"].map { |c, n| eco.fmt(c, n) }.join(", ")
          bal = "empty" if bal.empty?
          held = a["held"].empty? ? "" : " (#{a['held'].map { |c, n| eco.fmt(c, n) }.join(', ')} reserved)"
          frozen = a["frozen"] ? " [FROZEN]" : ""
          "#{a['name'] || a['id']}: #{bal}#{held}#{frozen}"
        end

        def tx_row(eco, t, account)
          mine = t["legs"].select { |id, _, _| id == account }
          amount = mine.map { |_, c, d| "#{d.positive? ? '+' : ''}#{eco.fmt(c, d)}" }.join(", ")
          what = [t["type"], t.dig("meta", "to") || t.dig("meta", "source") || t.dig("meta", "sink") || t.dig("meta", "for") ||
                  t.dig("meta", "reason")].compact.join(" ")
          [t["id"], Time.at(t["at"].to_f).utc.strftime("%m-%d %H:%M"), what[0, 40], amount]
        end

        def staff_account(ctx, eco, word)
          word = word.to_s.strip
          ctx.fail!("Which account?") if word.empty?
          return eco.ledger.account(word) if eco.ledger.exist?(word)

          ch = ctx.world.character(word) || (eco.find_character(word) rescue nil) # rubocop:disable Style/RescueModifier
          ctx.fail!("No account or player #{word}.") unless ch
          eco.ledger.account(eco.wallet_id(ch)) || eco.ledger.open(eco.wallet_id(ch), kind: "wallet", owner: ch.id, name: ch.name)
        end

        def staff_holder(ctx, eco, word)
          return word if eco.ledger.exist?(word)

          ctx.world.character(word) || staff_account(ctx, eco, word)["id"]
        end
      end
    end
  end
end
