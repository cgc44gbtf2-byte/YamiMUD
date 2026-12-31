# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Territorial claims (docs/TERRITORY.md#commands): `territory` and its
      # words, and for staff `territoryadmin`. Names and extra aliases are
      # config (territory.commands, territory.aliases). Every check is the
      # territory system's own: these commands only parse and show.
      module TerritoryCommands
        module_function

        DEFAULTS = { "territory" => %w[territories], "territoryadmin" => [] }.freeze

        WORDS = %w[here list inspect map claim found expand contract relinquish cancel transfer accept decline grant borders
                   permissions policy invite revoke delegate dismiss treasury upkeep history relation agree].freeze

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          @names = names
          r.register(names["territory"], aliases: al.("territory"), priority: 0, category: "territory",
                                         usage: "#{names['territory']} [#{WORDS.join('|')}] ...",
                                         help: "Territories: who holds this place and what they allow; claim, found, expand and give up land; " \
                                               "transfers, permits, policies, the treasury, upkeep, diplomacy and history. " \
                                               "'#{names['territory']}' alone shows where you are.") { |ctx| territory(ctx) }
          r.register(names["territoryadmin"], aliases: al.("territoryadmin"), priority: 0, abbrev: false, category: "staff", capability: "admin",
                                              usage: "#{names['territoryadmin']} <assign <t> <controller|none>|state <t> <state>|addroom <t> [room]|" \
                                                     "removeroom <t> [room]|stat <t> <stat> <value>|repair <t>|validate|audit [t]|sweep>",
                                              help: "Territories as staff: assign holders, set states, move boundaries, mend what is broken " \
                                                    "(each change audited).") { |ctx| admin(ctx) }
        end

        def cmd_name(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.territories
          ctx.fail!("There are no territories in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        # A territory by name or id; "here" (or nothing) for the innermost one here.
        def holding!(ctx, s, word, inner: true)
          w = word.to_s.strip
          if w.empty? || w == "here"
            list = s.at(ctx.actor.room)
            h = inner ? list.last : list.first
            ctx.fail!("No territory claims this place.") unless h
            return h
          end
          s.find_holding(w) || ctx.fail!("There is no territory called #{w}.")
        end

        # "me", "faction:id", a player's name, a faction's id.
        def controller_arg(ctx, s, word)
          w = word.to_s.strip
          ctx.fail!("Whom? (me, a player, faction:<id>, org:<name>)") if w.empty?
          return "c:#{ctx.actor.id}" if %w[me myself].include?(w.downcase)
          return w if w.include?(":")

          if (c = player(ctx, w))
            return "c:#{c.id}"
          end
          return "faction:#{w.downcase}" if s.faction_entry(w.downcase)

          ctx.fail!("There is no one called #{w}.")
        end

        def player(ctx, name)
          ctx.world.character(name.to_s) ||
            YamiMUD.best_effort("territory: load player") { ctx.engine.players.load(name.to_s) }.then { |c| c.is_a?(Character) ? c : nil }
        end

        def player!(ctx, name)
          player(ctx, name) || ctx.fail!("There is no one called #{name}.")
        end

        # "<territory words> <keyword> <rest>": the territory is everything
        # before the first keyword.
        def split_at(words, *keys)
          i = words.index { |w| keys.include?(w.downcase) }
          i ? [words[0...i].join(" "), words[i].downcase, words[(i + 1)..].join(" ")] : [words.join(" "), nil, ""]
        end

        def territory(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "here").downcase
          rest = w.join(" ")
          guarded(ctx) do
            case verb
            when "here" then show(ctx, s.here_text(me))
            when "list" then show(ctx, s.list_text(me, rest))
            when "inspect", "info", "show" then show(ctx, s.inspect_text(me, holding!(ctx, s, rest)))
            when "map" then show(ctx, s.map_text(me, rest.empty? ? nil : holding!(ctx, s, rest)))
            when "borders", "border" then show(ctx, s.borders_text(holding!(ctx, s, rest)))
            when "history" then show(ctx, s.history_text(holding!(ctx, s, rest)))
            when "permissions", "perms", "rights" then permissions(ctx, s, w)
            when "claim" then claim(ctx, s, w)
            when "found", "settle" then found(ctx, s, w)
            when "expand"
              h = rest.empty? ? owned_near(ctx, s) : holding!(ctx, s, rest)
              s.expand!(me, h)
              ctx.reply("#{me.room.name} is now part of #{h.name}.")
            when "contract", "release"
              h = holding!(ctx, s, rest)
              s.contract!(me, h, me.room)
              ctx.reply("#{h.name} gives up #{me.room.name}.")
            when "relinquish", "abandon"
              h = holding!(ctx, s, rest)
              s.relinquish!(me, h)
              ctx.reply("You give up #{h.name}.")
            when "cancel"
              h = holding!(ctx, s, rest)
              s.cancel_claim!(me, h)
              ctx.reply("You abandon the claim on #{h.name}.")
            when "transfer", "offer" then transfer(ctx, s, w)
            when "accept"
              h = holding!(ctx, s, rest)
              s.accept_transfer!(me, h)
              ctx.reply("#{h.name} is now held by #{s.controller_name(h.controller)}.")
            when "decline", "withdraw"
              h = holding!(ctx, s, rest)
              s.decline_transfer!(me, h)
              ctx.reply("The offer of #{h.name} is withdrawn.")
            when "grant"
              name, _, to = split_at(w, "to")
              h = holding!(ctx, s, name)
              s.grant!(me, h, controller_arg(ctx, s, to))
              ctx.reply("#{h.name} is granted to #{s.controller_name(h.controller)}.")
            when "policy", "policies" then policy(ctx, s, w)
            when "invite", "permit" then invite(ctx, s, w)
            when "revoke"
              name, _, rest2 = split_at(w, "from")
              who_words = name.split
              # "revoke <player> [topic] from <territory>"
              who = player!(ctx, who_words.shift.to_s)
              h = holding!(ctx, s, rest2)
              s.revoke_permit!(me, h, who, who_words.first)
              ctx.reply("#{who.name} no longer has a permit#{who_words.first ? " for #{who_words.first}" : ''} in #{h.name}.")
            when "delegate", "officer"
              name, _, h_words = split_at(w, "in")
              h_words, with, powers = split_at(h_words.split, "with")
              who = player!(ctx, name)
              h = holding!(ctx, s, h_words)
              sov = with && powers.downcase.include?("sovereign")
              s.delegate!(me, h, who, sovereignty: sov)
              ctx.reply("#{who.name} now acts for #{h.name}'s holder there#{sov ? ', and may give it away' : ''}.")
            when "dismiss"
              name, _, h_words = split_at(w, "in")
              who = player!(ctx, name)
              h = holding!(ctx, s, h_words)
              s.dismiss!(me, h, who.id)
              ctx.reply("#{who.name} no longer acts for #{h.name}.")
            when "treasury" then treasury(ctx, s, w)
            when "upkeep"
              name, kw, = split_at(w, "pay")
              h = holding!(ctx, s, name)
              if kw
                s.pay_upkeep_now!(me, h)
                ctx.reply("The upkeep of #{h.name} is paid.")
              else
                spec = s.upkeep_spec(h)
                ctx.reply(spec ? "#{h.name}: #{s.upkeep_words(h, spec)}" : "#{h.name} has no upkeep.")
              end
            when "relation", "relations", "diplomacy" then relation(ctx, s, w)
            when "agree", "agreement" then agree(ctx, s, w)
            else ctx.fail!("#{cmd_name('territory')} #{WORDS.join('|')}")
            end
          end
        end

        # The territory here that the actor governs, whose border it stands
        # on (expand with no name): one that has a neighbouring room.
        def owned_near(ctx, s)
          me = ctx.actor
          room = me.room
          cands = s.holdings.select { |h| s.authority?(me, h) }
          near = cands.select { |h| !s.includes?(h, room) && s.neighbours(room.id).any? { |n| (r = ctx.world.room(n)) && s.includes?(h, r) } }
          ctx.fail!(near.empty? ? "None of your territories borders this place: name one." : "Which territory? (#{near.map(&:name).join(', ')})") unless near.size == 1
          near.first
        end

        # claim [<territory>] [as <controller>] [by <method>]
        def claim(ctx, s, w)
          name, = split_at(w, "as", "by")
          as = (i = w.index { |x| x.casecmp?("as") }) ? w[i + 1] : nil
          by = (i = w.index { |x| x.casecmp?("by") }) ? w[i + 1] : nil
          h = holding!(ctx, s, name)
          if by && !YamiMUD::Territory::PLAYER_METHODS.include?(by.downcase)
            ctx.fail!("Claim by #{YamiMUD::Territory::PLAYER_METHODS.join(', ')}; land is granted or transferred by its holders, and awarded by the game.")
          end
          ctrl = as && controller_arg(ctx, s, as)
          s.claim!(ctx.actor, h, as: ctrl, method: by || (h["price"] ? "purchase" : "unoccupied"))
          if h.state == "pending"
            ctx.reply("You stake a claim on #{h.name}: it is yours #{s.fmt_time(h.st.dig('pending', 'until'))}, if nothing stops it.")
          else
            ctx.reply("#{h.name} is now held by #{s.controller_name(h.controller)}.")
          end
        end

        # found <type> <name...> [as <controller>]
        def found(ctx, s, w)
          type = w.shift or ctx.fail!("Found what? (#{s.foundable_types.map { |t| t.name.downcase }.uniq.join(', ')})")
          name, = split_at(w, "as")
          as = (i = w.index { |x| x.casecmp?("as") }) ? w[i + 1] : nil
          h = s.found!(ctx.actor, type, name, as: as && controller_arg(ctx, s, as))
          if h.state == "pending"
            ctx.reply("You stake out #{h.name}: it is founded #{s.fmt_time(h.st.dig('pending', 'until'))}.")
          else
            ctx.reply("You found #{h.name} here.")
          end
        end

        # transfer <territory> to <controller> [for <price>]
        def transfer(ctx, s, w)
          name, kw, rest = split_at(w, "to")
          ctx.fail!("Usage: #{cmd_name('territory')} transfer <territory> to <player|faction:id> [for <price>]") unless kw
          to_words, = split_at(rest.split, "for")
          price = (i = w.index { |x| x.casecmp?("for") }) ? w[(i + 1)..].join(" ") : nil
          h = holding!(ctx, s, name)
          amount = nil
          cur = nil
          if price && !price.empty?
            c, n = YamiMUD.best_effort("territory: price") { ctx.engine.economy.parse_money(price, at: ctx.actor.room) }
            ctx.fail!("How much? (#{price})") unless n
            amount = n
            cur = c.respond_to?(:id) ? c.id : c.to_s
          end
          o = s.offer_transfer!(ctx.actor, h, controller_arg(ctx, s, to_words), price: amount, currency: cur)
          ctx.reply("You offer #{h.name} to #{s.controller_name(o['to'])}#{amount ? " for #{s.money_text(cur, amount)}" : ''}. " \
                    "They accept with '#{cmd_name('territory')} accept #{h.id}'.")
        end

        # permissions [<territory>|here] [for <player>]
        def permissions(ctx, s, w)
          _, kw, who = split_at(w, "for")
          c = kw ? player!(ctx, who) : ctx.actor
          ctx.fail!("Only staff look at others' permissions.") if kw && !c.equal?(ctx.actor) && !s.staff?(ctx.actor) &&
                                                                    s.at(ctx.actor.room).none? { |h| s.authority?(ctx.actor, h) }
          show(ctx, s.permissions_text(c, ctx.actor.room))
        end

        # policy <territory> [<topic> <rule|default>]
        def policy(ctx, s, w)
          topic_i = w.index { |x| YamiMUD::Territory::TOPICS.include?(x.downcase) }
          name = topic_i ? w[0...topic_i].join(" ") : w.join(" ")
          h = holding!(ctx, s, name)
          unless topic_i
            return show(ctx, "{bwhite}Policies of #{h.name}{x}\n" + YamiMUD::Territory::TOPICS.map { |t| "  #{t.ljust(12)} #{s.rule_word(s.rule_for(h, t))}" }.join("\n") +
                             "\nSet one: #{cmd_name('territory')} policy #{h.id} <topic> <public|members|allies|controller|none|default|{json}>")
          end
          topic = w[topic_i].downcase
          raw = w[(topic_i + 1)..].join(" ")
          return ctx.reply("#{h.name}, #{topic}: #{s.rule_word(s.rule_for(h, topic))}") if raw.empty?

          rule = if raw.start_with?("{")
                   begin
                     JSON.parse(raw)
                   rescue JSON::ParserError
                     ctx.fail!("That isn't a rule ({\"default\": \"deny\", \"allow\": [\"members\"]}).")
                   end
                 else
                   raw.downcase
                 end
          ctx.fail!("Rules: public, members, allies, controller, none, default, or {json}.") if rule.is_a?(String) && !(YamiMUD::Territory::RULE_WORDS + ["default"]).include?(rule)
          r = s.set_policy!(ctx.actor, h, topic, rule)
          ctx.reply("#{h.name}, #{topic}: #{s.rule_word(r)}.")
        end

        # invite <player> [<topic>|all] [for <hours>] [to <territory>]
        def invite(ctx, s, w)
          head, _, terr = split_at(w, "to", "in")
          hw = head.split
          hours = nil
          if (i = hw.index { |x| x.casecmp?("for") })
            hours = Float(hw[i + 1].to_s.delete_suffix("h"), exception: false) or ctx.fail!("For how many hours?")
            hw = hw[0...i]
          end
          who = player!(ctx, hw.shift.to_s)
          topic = (hw.shift || "all").downcase
          h = holding!(ctx, s, terr)
          s.grant_permit!(ctx.actor, h, who, topic, hours: hours)
          ctx.reply("#{who.name} has a permit (#{topic}) in #{h.name} for #{(hours || s.policy('permit_hours')).to_f.round(1)} hours.")
          who.send_text("{green}#{ctx.actor.name} gives you a permit (#{topic}) in #{h.name}.{x}") if who.world && who.respond_to?(:send_text)
        end

        # treasury [<territory>] [deposit|withdraw <amount>]
        def treasury(ctx, s, w)
          name, kw, amount = split_at(w, "deposit", "withdraw", "pay", "take")
          h = holding!(ctx, s, name)
          return show(ctx, s.treasury_text(ctx.actor, h)) unless kw

          c, n = YamiMUD.best_effort("territory: amount") { ctx.engine.economy.parse_money(amount, at: ctx.actor.room) }
          ctx.fail!("How much?") unless n
          cur = c.respond_to?(:id) ? c.id : c.to_s
          if %w[deposit pay].include?(kw)
            s.deposit!(ctx.actor, h, n, cur)
            ctx.reply("You pay #{s.money_text(cur, n)} into the treasury of #{h.name}.")
          else
            s.withdraw!(ctx.actor, h, n, cur)
            ctx.reply("You take #{s.money_text(cur, n)} from the treasury of #{h.name}.")
          end
        end

        # relation <territory> <controller> [allied|neutral|hostile]
        def relation(ctx, s, w)
          rel = w.last.to_s.downcase
          if YamiMUD::Territory::RELATIONS.include?(rel)
            w = w[0...-1]
          else
            rel = nil
          end
          other = w.pop
          h = holding!(ctx, s, w.join(" "))
          ctx.fail!("Usage: #{cmd_name('territory')} relation <territory> <controller> [allied|neutral|hostile]") unless other && h.controller
          ref = controller_arg(ctx, s, other)
          if rel
            out = s.declare!(ctx.actor, h, ref, relation: rel)
            ctx.reply("#{h.name} declares itself #{rel} to #{s.controller_name(ref)} (in force: #{out['relation']}).")
          else
            ctx.reply("#{h.name} and #{s.controller_name(ref)}: #{s.relation(h.controller, ref)}; agreements: " \
                      "#{(a = YamiMUD::Territory::AGREEMENTS.select { |k| s.agreement?(h.controller, ref, k) }).empty? ? 'none' : a.join(', ')}.")
          end
        end

        # agree <territory> <controller> <agreement> [<hours>|end]
        def agree(ctx, s, w)
          hours = nil
          if w.last.to_s.casecmp?("end")
            hours = 0
            w = w[0...-1]
          elsif (f = Float(w.last.to_s.delete_suffix("h"), exception: false))
            hours = f
            w = w[0...-1]
          end
          kind = w.pop.to_s.downcase
          other = w.pop
          h = holding!(ctx, s, w.join(" "))
          ctx.fail!("Usage: #{cmd_name('territory')} agree <territory> <controller> <#{YamiMUD::Territory::AGREEMENTS.join('|')}> [hours|end]") unless other
          ref = controller_arg(ctx, s, other)
          out = s.declare!(ctx.actor, h, ref, agreement: kind, hours: hours)
          ctx.reply(hours&.zero? ? "#{h.name} ends its #{kind.tr('_', ' ')} agreement with #{s.controller_name(ref)}." :
                    "#{h.name} keeps a #{kind.tr('_', ' ')} agreement with #{s.controller_name(ref)}#{out['agreements'].include?(kind) ? ' (in force)' : ' (once they agree too)'}.")
        end

        # -- staff ----------------------------------------------------------------------------------

        def admin(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "").downcase
          guarded(ctx) do
            case verb
            when "assign"
              ctrl = w.pop
              h = holding!(ctx, s, w.join(" "))
              s.assign!(me, h, ctrl == "none" ? nil : controller_arg(ctx, s, ctrl), why: "staff")
              ctx.reply("#{h.name}: #{h.state}, #{s.controller_name(h.controller)}.")
            when "state"
              to = w.pop.to_s.downcase
              h = holding!(ctx, s, w.join(" "))
              s.change_state!(h, to, by: me, why: "staff", force: true)
              ctx.reply("#{h.name} is now #{h.state}.")
            when "addroom", "removeroom"
              h = holding!(ctx, s, w.shift.to_s)
              room = w.empty? ? me.room : (ctx.world.room(w.first) || ctx.fail!("No room #{w.first}."))
              verb == "addroom" ? s.expand!(me, h, room) : s.contract!(me, h, room)
              ctx.reply("#{h.name}: #{verb == 'addroom' ? 'added' : 'removed'} #{room.id}.")
            when "stat"
              value = w.pop
              stat = w.pop
              h = holding!(ctx, s, w.join(" "))
              v = Float(value.to_s, exception: false) or ctx.fail!("A value is a number.")
              s.set_stat!(h, stat, v, reason: "staff", by: me)
              s.history!(h, "stat", by: s.actor_ref(me), stat: stat, value: v)
              ctx.reply("#{h.name}: #{stat} #{h.stat(stat).round(2)}.")
            when "repair"
              h = holding!(ctx, s, w.join(" "))
              done = s.repair!(me, h)
              ctx.reply(done.empty? ? "Nothing to mend in #{h.name}." : "#{h.name}: #{done.join('; ')}.")
            when "validate"
              list = s.validate
              show(ctx, list.empty? ? "Every territory is sound." : list.map { |p| "#{p['severity']}: #{p['territory'] || '-'}: #{p['problem']}" }.join("\n"))
            when "audit"
              h = w.empty? ? nil : holding!(ctx, s, w.join(" "))
              list = s.audit_log(40, territory: h&.id)
              show(ctx, list.empty? ? "Nothing audited yet." : list.map { |e| "#{Time.at(e['t'].to_i).utc.strftime('%m-%d %H:%M')} #{e['territory']} #{e['event']} #{e.except('t', 'territory', 'event').map { |k, v| "#{k}=#{v}" }.join(' ')}" }.join("\n"))
            when "sweep"
              s.sweep!
              ctx.reply("Territories worked out.")
            else ctx.fail!("#{cmd_name('territoryadmin')} assign|state|addroom|removeroom|stat|repair|validate|audit|sweep")
            end
          end
        end
      end
    end
  end
end
