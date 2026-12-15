# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Property ownership (docs/PROPERTY.md#commands): `property` and its
      # words, and for staff `propertyadmin`. Names and extra aliases are
      # config (property.commands, property.aliases). Every check is the
      # property system's own: these commands only parse and show.
      module PropertyCommands
        module_function

        DEFAULTS = { "property" => %w[properties], "propertyadmin" => [] }.freeze
        WORDS = %w[here list inspect buy sell unlist offer accept auction bid transfer rent lease invite revoke permissions role group lock
                   unlock key rekey code furnish unfurnish remodel expand upgrade taxes maintenance history finances reclaim].freeze

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          @names = names
          r.register(names["property"], aliases: al.("property"), priority: 0, category: "property",
                                        usage: "#{names['property']} [#{WORDS.join('|')}] ...",
                                        help: "Property: houses, shops, workshops, warehouses, farms, hangars, land. Buy, sell, auction, rent and lease them; " \
                                              "invite guests, set permissions, make keys and codes; furnish, remodel, expand and upgrade them; pay their " \
                                              "taxes and upkeep. '#{names['property']}' alone shows where you are.") { |ctx| property(ctx) }
          r.register(names["propertyadmin"], aliases: al.("propertyadmin"), priority: 0, abbrev: false, category: "staff", capability: "admin",
                                             usage: "#{names['propertyadmin']} <assign <p> <owner|none>|list <p> <price>|endlease <p>|repair <p>|delete <p>|validate|audit [p]|sweep>",
                                             help: "Properties as staff: owners, listings, leases, repair and safe removal (each change audited).") { |ctx| admin(ctx) }
        end

        def cmd_name(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.properties
          ctx.fail!("There is no property in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        def estate!(ctx, s, word)
          w = word.to_s.strip
          if w.empty? || w == "here"
            return (ctx.actor.room && s.at(ctx.actor.room)) || ctx.fail!("This place isn't part of any property: name one.")
          end

          s.find_estate(w) || ctx.fail!("There is no property called #{w}.")
        end

        def player(ctx, name)
          ctx.world.character(name.to_s) ||
            YamiMUD.best_effort("property: load player") { ctx.engine.players.load(name.to_s) }.then { |c| c.is_a?(Character) ? c : nil }
        end

        def player!(ctx, name) = player(ctx, name) || ctx.fail!("There is no one called #{name}.")

        # "me", kind:id, a player's name.
        def owner_arg(ctx, word)
          w = word.to_s.strip
          ctx.fail!("Whom? (me, a player, faction:<id>, org:<name>, biz:<id>)") if w.empty?
          return "c:#{ctx.actor.id}" if %w[me myself].include?(w.downcase)
          return w if w.include?(":")

          "c:#{player!(ctx, w).id}"
        end

        def split_at(words, *keys)
          i = words.index { |w| keys.include?(w.downcase) }
          i ? [words[0...i].join(" "), words[i].downcase, words[(i + 1)..].join(" ")] : [words.join(" "), nil, ""]
        end

        def option(words, key)
          i = words.index { |w| w.casecmp?(key) }
          i ? words[i + 1] : nil
        end

        def amount(ctx, text)
          c, n = YamiMUD.best_effort("property: amount") { ctx.engine.economy.parse_money(text.to_s, at: ctx.actor.room) }
          ctx.fail!("How much? (#{text})") unless n
          [n, c.respond_to?(:id) ? c.id : c.to_s]
        end

        def item_in(ctx, pool, word)
          Targeting.find(pool, word.to_s) || ctx.fail!("You don't see #{word} there.")
        end

        def property(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "here").downcase
          rest = w.join(" ")
          guarded(ctx) do
            case verb
            when "here" then show(ctx, s.here_text(me))
            when "list" then show(ctx, s.list_text(me, rest))
            when "inspect", "info", "show" then show(ctx, s.inspect_text(me, estate!(ctx, s, rest)))
            when "buy", "purchase"
              name, _, as = split_at(w, "as")
              p = estate!(ctx, s, name)
              s.buy!(me, p, as: as.empty? ? nil : owner_arg(ctx, as))
              ctx.reply("#{p.name} is now owned by #{s.owners_text(p)}.")
            when "sell"
              name, kw, price = split_at(w, "for", "at")
              ctx.fail!("Usage: #{cmd_name('property')} sell <property> for <price>") unless kw
              p = estate!(ctx, s, name)
              n, cur = amount(ctx, price)
              s.list!(me, p, n, cur)
              ctx.reply("#{p.name} is for sale at #{s.money(cur, n)}.")
            when "unlist"
              p = estate!(ctx, s, rest)
              s.unlist!(me, p)
              ctx.reply("#{p.name} is no longer for sale.")
            when "offer"
              name, kw, tail = split_at(w, "to")
              ctx.fail!("Usage: #{cmd_name('property')} offer <property> to <buyer> for <price>") unless kw
              who, _, price = split_at(tail.split, "for")
              p = estate!(ctx, s, name)
              n, cur = price.empty? ? [0, nil] : amount(ctx, price)
              o = s.offer!(me, p, owner_arg(ctx, who), n, cur)
              ctx.reply("You offer #{p.name} to #{s.owner_name(o['to'])} for #{s.money(o['currency'], o['price'])}. They accept with " \
                        "'#{cmd_name('property')} accept #{p.id}'.")
            when "accept"
              p = estate!(ctx, s, rest)
              s.accept_offer!(me, p)
              ctx.reply("#{p.name} is now owned by #{s.owners_text(p)}.")
            when "auction"
              name, kw, tail = split_at(w, "from", "at")
              ctx.fail!("Usage: #{cmd_name('property')} auction <property> from <price> [for <hours>]") unless kw
              price, _, hrs = split_at(tail.split, "for")
              p = estate!(ctx, s, name)
              n, cur = amount(ctx, price)
              a = s.auction!(me, p, n, hours: hrs.empty? ? nil : hrs.to_f, cur: cur)
              ctx.reply("#{p.name} goes to auction from #{s.money(a['currency'], a['min'])}.")
            when "bid"
              # bid <property> <amount>
              price = w.pop.to_s
              p = estate!(ctx, s, w.join(" "))
              n, = amount(ctx, price)
              b = s.bid!(me, p, n)
              ctx.reply("You bid #{s.money(p.st.dig('auction', 'currency'), b['amount'])} for #{p.name} (held until the auction ends).")
            when "transfer", "give"
              name, kw, tail = split_at(w, "to")
              ctx.fail!("Usage: #{cmd_name('property')} transfer <property> to <owner> [share <percent>]") unless kw
              who, _, share = split_at(tail.split, "share")
              p = estate!(ctx, s, name)
              s.transfer!(me, p, owner_arg(ctx, who), share: share.empty? ? nil : share.to_f)
              ctx.reply("#{p.name} is now owned by #{s.owners_text(p)}.")
            when "rent"
              p = estate!(ctx, s, rest)
              l = s.accept_lease!(me, p)
              ctx.reply("You lease #{p.name}: #{s.money(l['currency'], l['rent'])} every #{l['period'].to_f.round(1)} hours (deposit #{s.money(l['currency'], l['deposit'])}).")
            when "lease" then lease(ctx, s, w)
            when "invite"
              head, _, terr = split_at(w, "to")
              hw = head.split
              hours = option(hw, "for")
              who = player!(ctx, hw.first)
              p = estate!(ctx, s, terr)
              s.invite!(me, p, who, hours: hours&.delete_suffix("h")&.to_f)
              ctx.reply("#{who.name} is your guest at #{p.name}.")
              who.send_text("{green}#{me.name} invites you to #{p.name}.{x}") if who.world && who.respond_to?(:send_text)
            when "revoke"
              who_s, _, terr = split_at(w, "from")
              who = player!(ctx, who_s)
              p = estate!(ctx, s, terr)
              s.revoke!(me, p, who.id)
              ctx.reply("#{who.name} is no longer a guest at #{p.name}.")
            when "permissions", "perms" then permissions(ctx, s, w)
            when "role"
              # role <property> <player> <manager|employee|none>
              role = w.pop.to_s.downcase
              who = player!(ctx, w.pop)
              p = estate!(ctx, s, w.join(" "))
              s.set_role!(me, p, who, role)
              ctx.reply("#{who.name}: #{role} of #{p.name}.")
            when "group" then group(ctx, s, w)
            when "lock", "unlock"
              p = estate!(ctx, s, rest)
              n = door_all(ctx, s, p, verb == "lock")
              ctx.reply(n.zero? ? "#{p.name} has no doors to #{verb}." : "You #{verb} #{n} door#{'s' unless n == 1} of #{p.name}.")
            when "key"
              p = estate!(ctx, s, rest)
              k = s.make_key!(me, p)
              ctx.reply("You have #{k.name} made.")
            when "rekey"
              p = estate!(ctx, s, rest)
              s.rekey!(me, p)
              ctx.reply("The locks of #{p.name} are changed: every old key is useless.")
            when "code"
              # code <property> <code>          enter a code
              # code <property> set <code>|clear
              p = estate!(ctx, s, w.first)
              if w[1].to_s.casecmp?("set") || w[1].to_s.casecmp?("clear")
                s.set_code!(me, p, w[1].casecmp?("clear") ? nil : w[2])
                ctx.reply(w[1].casecmp?("clear") ? "#{p.name} takes no code now." : "The code of #{p.name} is set.")
              else
                s.enter_code!(me, p, w[1])
                ctx.reply("The lock of #{p.name} clicks: you may go in for a while.")
              end
            when "furnish", "place"
              item = item_in(ctx, me.items, rest)
              s.furnish!(me, item)
              ctx.reply("You place #{item.name} here.")
            when "unfurnish"
              item = item_in(ctx, me.room.contents.select { |e| e.is_a?(Item) }, rest)
              s.unfurnish!(me, item)
              ctx.reply("You take #{item.name} up again.")
            when "remodel" then remodel(ctx, s, w)
            when "expand"
              # expand <direction> [name...]
              p = estate!(ctx, s, "here")
              t = s.remodels_for(p).find { |x| x["action"] == "extension" } or ctx.fail!("#{p.name} can't be extended.")
              job = s.remodel!(me, p, t.id, args: { "dir" => w.shift, "name" => w.empty? ? nil : w.join(" ") }.compact)
              ctx.reply(job["ends"] ? "Work begins on a new room (#{((job['ends'] - s.now) / 60).ceil} minutes)." : "#{p.name} has a new room.")
            when "upgrade"
              p = estate!(ctx, s, rest)
              job = s.upgrade!(me, p)
              ctx.reply(job["ends"] ? "Work begins on #{p.name} (#{((job['ends'] - s.now) / 60).ceil} minutes)." : "#{p.name} is now #{s.current_tier(p)&.name}.")
            when "taxes", "tax" then show(ctx, s.charges_text(estate!(ctx, s, rest), "tax"))
            when "maintenance", "upkeep" then show(ctx, s.charges_text(estate!(ctx, s, rest), "maintenance"))
            when "history" then show(ctx, s.history_text(estate!(ctx, s, rest)))
            when "finances", "account" then finances(ctx, s, w)
            when "reclaim"
              got = s.reclaim!(me)
              ctx.reply(got.empty? ? "Nothing of yours could be found." : "You take back #{got.map(&:name).join(', ')}.")
            else ctx.fail!("#{cmd_name('property')} #{WORDS.join('|')}")
            end
          end
        end

        # lease <property> to <tenant> [for <rent>] [every <hours>] [periods <n>] [deposit <n>]
        # lease <property> end | evict
        def lease(ctx, s, w)
          me = ctx.actor
          if %w[end evict].include?(w.last.to_s.downcase)
            what = w.pop.downcase
            p = estate!(ctx, s, w.join(" "))
            what == "end" ? s.terminate_lease!(me, p) : s.evict!(me, p)
            return ctx.reply(what == "end" ? "The lease of #{p.name} ends." : "The tenant of #{p.name} is evicted; their belongings are held for them.")
          end
          name, kw, tail = split_at(w, "to")
          ctx.fail!("Usage: #{cmd_name('property')} lease <property> to <tenant> [for <rent>] [every <hours>] [periods <n>] [deposit <n>]") unless kw
          tw = tail.split
          stop = tw.index { |x| %w[for every periods deposit].include?(x.downcase) } || tw.size
          who = tw[0...stop].join(" ")
          p = estate!(ctx, s, name)
          rent = option(tw, "for")&.then { |x| amount(ctx, x).first }
          t = s.offer_lease!(me, p, owner_arg(ctx, who), rent: rent, period: option(tw, "every")&.to_f, periods: option(tw, "periods")&.to_i,
                                                         deposit: option(tw, "deposit")&.to_f)
          ctx.reply("You offer #{s.owner_name(t['to'])} a lease of #{p.name}: #{s.money(t['currency'], t['rent'])} every #{t['period'].round(1)} hours. " \
                    "They accept with '#{cmd_name('property')} rent #{p.id}'.")
        end

        # permissions <property> [<role> <perm,perm...>|default]
        def permissions(ctx, s, w)
          role_i = w.index { |x| YamiMUD::Property::ROLES.include?(x.downcase) }
          p = estate!(ctx, s, role_i ? w[0...role_i].join(" ") : w.join(" "))
          return show(ctx, s.permissions_text(ctx.actor, p)) unless role_i

          role = w[role_i].downcase
          raw = w[(role_i + 1)..].join(" ")
          perms = raw.casecmp?("default") ? nil : raw.split(/[\s,]+/).map(&:downcase)
          list = s.set_perms!(ctx.actor, p, role, perms)
          ctx.reply("#{p.name}, #{role}: #{list.join(', ').then { |x| x.empty? ? 'nothing' : x }}.")
        end

        # group <property> <name> add|remove <player> | perms <perm,...>
        def group(ctx, s, w)
          act_i = w.index { |x| %w[add remove perms].include?(x.downcase) } or ctx.fail!("Usage: #{cmd_name('property')} group <property> <name> add|remove <player> | perms <list>")
          name = w[act_i - 1]
          p = estate!(ctx, s, w[0...(act_i - 1)].join(" "))
          g = (p.st["groups"] || {})[name] || { "members" => [] }
          case w[act_i].downcase
          when "add" then s.set_group!(ctx.actor, p, name, members: Array(g["members"]) + [player!(ctx, w[act_i + 1]).id])
          when "remove" then s.set_group!(ctx.actor, p, name, members: Array(g["members"]) - [player!(ctx, w[act_i + 1]).id])
          else s.set_group!(ctx.actor, p, name, perms: w[(act_i + 1)..].join(" ").split(/[\s,]+/).map(&:downcase))
          end
          ctx.reply("Group #{name} of #{p.name} updated.")
        end

        # Locks (or unlocks) every door of a property, for those allowed doors.
        def door_all(ctx, s, p, lock)
          s.require!(ctx.actor, p, "doors")
          n = 0
          s.live_rooms(p).each do |r|
            r.exits.each_value do |ex|
              next unless ex.door?

              if lock
                ex.set_flag("closed")
                ex.set_flag("locked")
              else
                ex.clear_flag("locked")
              end
              back = ctx.world.reverse_exit(r, ex)
              if back&.door?
                lock ? (back.set_flag("closed") && back.set_flag("locked")) : back.clear_flag("locked")
                (b = ctx.world.room(ex.to.to_s)) && b.area&.room_changed(b)
              end
              r.area&.room_changed(r)
              n += 1
            end
          end
          n
        end

        # remodel <template> [<direction>] [<name or text...>]
        def remodel(ctx, s, w)
          p = estate!(ctx, s, "here")
          ctx.fail!("Remodel how? (#{s.remodels_for(p).map(&:id).join(', ')})") if w.empty?
          tid = w.shift
          t = s.find_remodel(p, tid) or ctx.fail!("#{p.name} can't be remodelled like that (#{s.remodels_for(p).map(&:id).join(', ')}).")
          args = case t["action"]
                 when "rename" then { "name" => w.join(" ") }
                 when "describe" then { "text" => w.join(" ") }
                 when "extension" then { "dir" => w.shift, "name" => w.empty? ? nil : w.join(" ") }.compact
                 when "connect" then { "dir" => w[0], "to" => w[1] }
                 when "door" then { "dir" => w[0] }
                 else {}
                 end
          job = s.remodel!(ctx.actor, p, t.id, args: args)
          ctx.reply(job["ends"] ? "Work begins (#{((job['ends'] - s.now) / 60).ceil} minutes)." : "Done: #{t.name.downcase}.")
        end

        # finances <property> [deposit|withdraw <amount>]
        def finances(ctx, s, w)
          name, kw, amt = split_at(w, "deposit", "withdraw", "pay", "take")
          p = estate!(ctx, s, name)
          unless kw
            s.require!(ctx.actor, p, "finances")
            return show(ctx, s.finances_text(p))
          end

          n, cur = amount(ctx, amt)
          if %w[deposit pay].include?(kw)
            s.deposit!(ctx.actor, p, n, cur)
            ctx.reply("You pay #{s.money(cur, n)} into the account of #{p.name}.")
          else
            s.withdraw!(ctx.actor, p, n, cur)
            ctx.reply("You take #{s.money(cur, n)} from the account of #{p.name}.")
          end
        end

        def admin(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "").downcase
          guarded(ctx) do
            case verb
            when "assign"
              who = w.pop
              p = estate!(ctx, s, w.join(" "))
              who == "none" ? s.release!(me, p, why: "staff") : s.grant!(me, p, { owner_arg(ctx, who) => 100.0 }, why: "staff")
              ctx.reply("#{p.name}: #{s.owners_text(p)}.")
            when "list"
              price = w.pop
              p = estate!(ctx, s, w.join(" "))
              n, cur = amount(ctx, price)
              p.st["listing"] = { "price" => n, "currency" => cur, "by" => "staff", "since" => s.now.round }
              s.history!(p, "listed", by: s.actor_ref(me), price: n)
              s.dirty!(p)
              ctx.reply("#{p.name} is for sale at #{s.money(cur, n)}.")
            when "endlease"
              p = estate!(ctx, s, w.join(" "))
              s.end_lease!(p, "ended", by: me)
              ctx.reply("The lease of #{p.name} is over.")
            when "repair"
              p = estate!(ctx, s, w.join(" "))
              done = s.repair!(me, p)
              ctx.reply(done.empty? ? "Nothing to mend in #{p.name}." : "#{p.name}: #{done.join('; ')}.")
            when "delete"
              p = estate!(ctx, s, w.join(" "))
              s.delete!(me, p, why: "staff")
              ctx.reply("#{p.name} is no longer a property; everything in it is safe.")
            when "validate"
              list = s.validate
              show(ctx, list.empty? ? "Every property is sound." : list.map { |x| "#{x['severity']}: #{x['property'] || '-'}: #{x['problem']}" }.join("\n"))
            when "audit"
              p = w.empty? ? nil : estate!(ctx, s, w.join(" "))
              list = s.audit_log(40, property: p&.id)
              show(ctx, list.empty? ? "Nothing audited yet." : list.map { |e| "#{Time.at(e['t'].to_i).utc.strftime('%m-%d %H:%M')} #{e['property']} #{e['event']} #{e.except('t', 'property', 'event').map { |k, v| "#{k}=#{v}" }.join(' ')}" }.join("\n"))
            when "sweep"
              s.sweep!
              ctx.reply("Properties worked out.")
            else ctx.fail!("#{cmd_name('propertyadmin')} assign|list|endlease|repair|delete|validate|audit|sweep")
            end
          end
        end
      end
    end
  end
end
