# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Parties (docs/PARTIES.md): the party command and party chat. Their
      # names and aliases are config (parties.command, parties.aliases,
      # parties.chat_command, parties.chat_aliases). Every check is the
      # party system's own: these commands only parse and show.
      module PartyCommands
        module_function

        SUBS = {
          "status" => "who is in your party, where, how they are",
          "create [name]" => "form a party (inviting someone forms one too)",
          "invite <player>" => "invite someone (leader, assistants)",
          "accept [party] | decline [party]" => "answer an invitation",
          "invites" => "invitations waiting for you",
          "leave" => "leave your party",
          "kick <member>" => "remove a member (leader, assistants)",
          "disband" => "end the party (leader)",
          "leader <member>" => "hand over leadership",
          "promote <member> | demote <member>" => "choose assistant leaders",
          "role [<member>] <role>|none" => "an organizational label (changes nothing you can do)",
          "ready [yes|no] | ready check [label]" => "ready checks",
          "follow [member|leader|off]" => "follow a member as they move",
          "assist [member] | protect <member>" => "join a member's fight; guard a member",
          "target <who>|clear | mark <who>|here [label]|clear" => "mark a target or a place for the party",
          "gather [label] | retreat <dir> | board <vehicle>" => "move the group (each by their own rules)",
          "loot [method] | loot master <member> | loot give <item> <member> | loot need|greed|pass [#]" => "loot",
          "rewards [method]" => "how rewards are shared",
          "list | join <party> | recruit <note>|off" => "recruitment",
          "visibility public|invite|private | name <name>" => "party settings",
          "announce <message> | history [n]" => "announcements; recent party messages",
          "privacy location on|off" => "whether your party sees where you are"
        }.freeze

        def register(r, config = {})
          name = (config["command"] || "party").to_s
          aliases = Array(config["aliases"] || ["group"]).map(&:to_s)
          chat = (config["chat_command"] || "pchat").to_s
          chat_aliases = Array(config["chat_aliases"] || %w[gt ptell]).map(&:to_s)
          r.register(name, aliases: aliases, priority: 30, category: "communication",
                           usage: "#{name} [#{SUBS.keys.first(6).map { |k| k.split.first }.join('|')}|...]  ('help #{name}')",
                           help: "Adventure together: #{SUBS.map { |k, v| "#{name} #{k} - #{v}" }.join('; ')}.") { |ctx| party(ctx) }
          r.register(chat, aliases: chat_aliases, priority: 30, category: "communication", usage: "#{chat} <message>",
                           help: "Speak to your party (wherever they can hear you).") do |ctx|
            ctx.require_args!
            guarded(ctx) { sys(ctx).chat(ctx.actor, ctx.args) }
          end
        end

        def sys(ctx)
          s = ctx.engine.parties
          ctx.fail!("There are no parties in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def fmt(ctx) = ctx.engine.presentation.format_for(ctx.session || ctx.actor)

        def player(ctx, word)
          ctx.fail!("Whom?") if word.to_s.strip.empty?
          c = ctx.world.character(word.strip)
          c = ctx.world.players.find { |x| x.name.downcase.start_with?(word.strip.downcase) } if c.nil? && word.strip.length >= 2
          ctx.fail!("No player called #{word} is online.") unless c&.online?
          c
        end

        def party(ctx)
          s = sys(ctx)
          me = ctx.actor
          words = ctx.argv
          sub = words.first.to_s.downcase
          rest = ctx.rest(1)
          guarded(ctx) do
            case sub
            when "", "status", "info", "who" then ctx.reply(status(ctx, s))
            when "create", "form" then s.create(me, name: rest.empty? ? nil : rest) && ctx.reply("You form a party. '#{s.cmd('invite')} <player>' to invite.")
            when "invite", "inv" then s.invite(me, player(ctx, rest))
            when "accept", "yes" then s.accept(me, rest)
            when "decline", "no" then s.decline(me, rest)
            when "invites" then ctx.reply(invites(ctx, s))
            when "leave", "quit" then s.leave(me)
            when "kick", "remove" then s.kick(me, rest) && ctx.reply("Done.")
            when "disband" then s.disband(me)
            when "leader", "lead" then s.set_leader(me, rest)
            when "promote" then s.promote(me, rest)
            when "demote" then s.demote(me, rest)
            when "role", "roles" then role(ctx, s, words.drop(1))
            when "ready", "rc" then ready(ctx, s, words.drop(1))
            when "follow" then s.follow(me, rest)
            when "unfollow" then s.follow(me, "off")
            when "assist" then assist(ctx, s, rest)
            when "protect", "guard" then protect(ctx, s, rest)
            when "target" then target(ctx, s, rest)
            when "mark" then mark(ctx, s, words.drop(1))
            when "gather" then s.gather(me, rest)
            when "retreat" then s.retreat(me, rest)
            when "board" then s.board(me, rest)
            when "loot" then loot(ctx, s, words.drop(1))
            when "rewards", "xp", "share" then rewards(ctx, s, rest)
            when "list", "listings", "lfg" then ctx.reply(listings(ctx, s))
            when "join" then s.join(me, rest)
            when "recruit" then s.recruit(me, rest)
            when "visibility", "open", "private", "public"
              s.set_visibility(me, sub == "visibility" ? rest : (sub == "open" ? "public" : sub))
            when "name", "rename" then s.rename(me, rest)
            when "announce", "ann" then ctx.require_args! && s.announce(me, rest)
            when "chat", "say", "tell" then s.chat(me, rest)
            when "history", "log" then ctx.reply(history(ctx, s, rest))
            when "privacy" then privacy(ctx, s, words.drop(1))
            when "help" then ctx.reply("See 'help #{ctx.command.name}'.")
            else ctx.fail!("Usage: #{ctx.command.name} #{SUBS.keys.map { |k| k.split.first }.uniq.join('|')} (see 'help #{ctx.command.name}')")
            end
          end
        end

        # -- views ---------------------------------------------------------------------------------

        def status(ctx, s)
          me = ctx.actor
          f = fmt(ctx)
          p = s.party_of(me)
          unless p
            inv = s.invites_for(me)
            hint = inv.empty? ? "" : "\n#{f.hint("#{inv.size} invitation#{'s' unless inv.size == 1}: '#{s.cmd('invites')}'.")}"
            return "You aren't in a party. '#{s.cmd('create')}' or '#{s.cmd('invite')} <player>' to form one.#{hint}"
          end
          info = s.info_payload(me, p)
          parts = [f.header(p.display_name, "#{p.size}/#{s.policy('max_size')}#{" (#{info['occupied']} with companions)" if info['occupied'] != p.size}")]
          parts << "#{f.c(:label, 'Leader:')} #{info['leader']}  #{f.c(:label, 'Open:')} #{{ 'invite' => 'by invitation', 'public' => 'to anyone', 'private' => 'private' }[p.visibility]}" \
                   "  #{f.c(:label, 'Loot:')} #{s.loot_words(info['loot'])}#{" (#{info['master']})" if info['loot'] == 'master' && info['master']}" \
                   "  #{f.c(:label, 'Rewards:')} #{info['rewards']}"
          parts << "#{f.c(:label, 'Recruiting:')} #{p.recruiting['note'].to_s.empty? ? 'yes' : p.recruiting['note']}" if p.recruiting
          rows_info = p.members.values.map { |m| [m, s.member_row(me, p, m)] }
          res_head = rows_info.map { |_, r| r["resources"] }.find { |x| x && !x.empty? }
          res_label = res_head ? res_head.map { |x| (x["abbrev"] || x["name"][0, 3]).to_s }.join("/") : "Condition"
          notes = []
          rows = rows_info.map do |m, r|
            mark = { "leader" => "*", "assistant" => "+" }.fetch(m.pos, " ")
            pcts = Array(r["resources"]).map { |x| x["pct"] }
            res = pcts.empty? ? "" : "#{pcts.join('/')}%"
            res = f.c(pcts.first.to_i >= 70 ? :good : (pcts.first.to_i >= 35 ? :warn : :bad), res) unless pcts.empty?
            state = if !m.online then f.c(:dim, "away")
                    elsif r["fighting"] then f.c(:bad, "fighting")
                    else ""
                    end
            ready = m.ready.nil? ? "" : (m.ready ? f.c(:good, "ready") : f.c(:bad, "not ready"))
            extra = [r["level"] && "level #{r['level'].round}", r["mount"] && "riding #{r['mount']}",
                     Array(r["companions"]).first(2).join(", ").then { |x| x.empty? ? nil : "with #{x}" },
                     Array(r["states"]).first(3).join(", ").then { |x| x.empty? ? nil : x },
                     (r["ranks"] || {}).map { |t, rk| "#{t.downcase} #{rk}" }.join(", ").then { |x| x.empty? ? nil : x }].compact
            notes << "  #{m.name}: #{extra.join('; ')}" unless extra.empty?
            ["#{mark}#{m.name}", r["role"] || "", res, r["here"] ? "here" : (r["location"] || ""), [state, ready].reject(&:empty?).join(" ")]
          end
          parts << f.table(rows, headers: ["Member", "Role", res_label, "Where", "State"])
          parts.concat(notes)
          (info["marks"] || {}).each do |k, mk|
            parts << if mk["elsewhere"]
                       "#{f.c(:label, "#{k.capitalize}:")} marked by #{mk['by']} (elsewhere)"
                     elsif k == "target"
                       "#{f.c(:label, 'Target:')} #{mk['name']} (marked by #{mk['by']})"
                     else
                       "#{f.c(:label, mk['kind'] == 'gather' ? 'Gather at:' : 'Marked:')} #{s.location_words(me, ctx.world.room(mk['room']))}#{" - #{mk['label']}" if mk['label']} (#{mk['by']})"
                     end
          end
          parts << "#{f.c(:label, 'Ready check:')} #{info['check']['label'] || 'running'}, #{info['check']['expires']}s left" if info["check"]
          rolls = s.rolls_for(p)
          parts << "#{f.c(:label, 'Rolls:')} #{rolls.map { |r| "##{r['n']} #{r['name']}" }.join(', ')} ('#{s.cmd('loot')} need|greed|pass <#>')" unless rolls.empty?
          parts << f.hint("* leader, + assistant. '#{s.cmd('follow')}' to move with the leader; '#{ctx.engine.config['parties.chat_command'] || 'pchat'} <message>' to talk.")
          f.lines(*parts)
        end

        def invites(ctx, s)
          list = s.invites_for(ctx.actor)
          return "No party invitations wait for you." if list.empty?

          f = fmt(ctx)
          f.lines(f.header("Party invitations"),
                  f.table(list.map { |p, i| [p.display_name, i["by_name"], "#{p.size}/#{s.policy('max_size')}", "#{(i['until'] - s.now).round}s"] },
                          headers: %w[Party From Size Expires]),
                  f.hint("'#{s.cmd('accept')} [party]' or '#{s.cmd('decline')} [party]'."))
        end

        def listings(ctx, s)
          f = fmt(ctx)
          list = s.listed.reject { |p| p.member?(ctx.actor.id) }
          return "No parties are looking for members." if list.empty?

          rows = list.sort_by { |p| -p.size }.first(30).map do |p|
            [p.display_name, p.leader&.name.to_s, "#{p.size}/#{s.policy('max_size')}", p.visibility == "public" ? "open" : "ask",
             p.recruiting ? p.recruiting["note"].to_s : ""]
          end
          f.lines(f.header("Parties", "#{list.size} listed"), f.table(rows, headers: %w[Party Leader Size Join Note]),
                  f.hint("'#{s.cmd('join')} <party>' (an open party at once; otherwise the leader is asked)."))
        end

        def history(ctx, s, n)
          f = fmt(ctx)
          list = s.history_for(ctx.actor, n.to_s.empty? ? 20 : n.to_i)
          return "Nothing has been said in your party." if list.empty?

          f.lines(f.header("Party history"), *list.map do |h|
            t = Time.at(h["t"].to_f).strftime("%H:%M")
            case h["kind"]
            when "chat" then "#{f.c(:dim, t)} #{h['from']}: #{ANSI.escape(h['text'])}"
            when "announce" then "#{f.c(:dim, t)} #{h['from']} announces: #{ANSI.escape(h['text'])}"
            else "#{f.c(:dim, t)} #{f.c(:dim, ANSI.escape(h['text']))}"
            end
          end)
        end

        # -- subcommands ---------------------------------------------------------------------------

        def role(ctx, s, words)
          if words.empty?
            roles = s.defs.all(:role).values
            ctx.fail!("This game has no party roles.") if roles.empty?
            ctx.reply("Party roles (labels only; they change nothing you can do): #{roles.map { |r| r['abbrev'] ? "#{r.name} (#{r['abbrev']})" : r.name }.join(', ')}.")
            return
          end
          if words.size == 1
            s.set_role(ctx.actor, nil, words.first)
          else
            s.set_role(ctx.actor, words.first, words.drop(1).join(" "))
          end
        end

        def ready(ctx, s, words)
          me = ctx.actor
          p = s.require_party!(me)
          case words.first.to_s.downcase
          when "check", "start" then s.ready_check(me, words.drop(1).join(" "))
          when "no", "n", "wait" then s.answer_ready(me, false)
          when "yes", "y", "ready", ""
            if p.check then s.answer_ready(me, true)
            elsif s.allowed?(p, me, "ready") then s.ready_check(me)
            else ctx.fail!("There is no ready check running.")
            end
          else s.ready_check(me, words.join(" "))
          end
        end

        def assist(ctx, s, word)
          me = ctx.actor
          p = s.require_party!(me)
          unless word.to_s.strip.empty?
            c = player(ctx, word)
            ctx.fail!("#{c.name} isn't in your party.") unless p.member?(c.id)
            return combat(ctx, "assist", c.name.downcase)
          end
          if (mk = p.marks["target"]) && (t = ctx.world.find(mk["id"])) && t.room.equal?(me.room)
            return combat(ctx, "attack", t.respond_to?(:keywords) && t.keywords.first ? t.keywords.first : t.name)
          end
          lead = p.leader && s.char_of(p.leader)
          ctx.fail!("Assist whom? (no target is marked)") unless lead && !lead.equal?(me)
          combat(ctx, "assist", lead.name.downcase)
        end

        def protect(ctx, s, word)
          p = s.require_party!(ctx.actor)
          c = player(ctx, word)
          ctx.fail!("#{c.name} isn't in your party.") unless p.member?(c.id)
          combat(ctx, "defend", c.name.downcase)
        end

        # A combat command, run as if typed (combat decides everything).
        def combat(ctx, verb, args)
          cmd = ctx.engine.commands.lookup(verb, ctx.role) or ctx.fail!("There is no combat in this world.")
          cmd.call(Commands::Context.new(engine: ctx.engine, session: ctx.session, actor: ctx.actor, command: cmd, verb: verb, args: args))
        end

        def target(ctx, s, word)
          return s.clear_marks(ctx.actor) if %w[clear off none].include?(word.to_s.downcase.strip)

          ctx.fail!("Mark whom?") if word.to_s.strip.empty?
          t = ctx.find_target(word, where: %i[room]) or ctx.fail!("You don't see that here.")
          s.mark_target(ctx.actor, t)
        end

        def mark(ctx, s, words)
          case words.first.to_s.downcase
          when "here", "location", "spot" then s.mark_location(ctx.actor, words.drop(1).join(" "))
          when "clear", "off" then s.clear_marks(ctx.actor)
          else target(ctx, s, words.join(" "))
          end
        end

        def loot(ctx, s, words)
          me = ctx.actor
          p = s.require_party!(me)
          case (w = words.first.to_s.downcase)
          when "" then ctx.reply(loot_view(ctx, s, p))
          when "master" then s.set_master(me, words.drop(1).join(" "))
          when "give"
            ctx.fail!("Usage: #{s.cmd('loot')} give <item> <member>") if words.size < 3
            item = loot_item(ctx, s, words[1])
            s.give_loot(me, item, words.drop(2).join(" "))
          when "need", "greed", "pass"
            # (a roll to answer; "need" alone with none pending chooses need before greed)
            if s.rolls_for(p).empty? && words.size == 1 && w == "need" then s.set_loot_method(me, "need_greed")
            else s.answer_roll(me, words.drop(1).join(" "), w)
            end
          when "rolls" then ctx.reply(loot_view(ctx, s, p))
          else s.set_loot_method(me, words.join("_"))
          end
        end

        def loot_item(ctx, s, word)
          here = ctx.room.contents.select { |x| x.is_a?(Item) }
          pool = here + here.flat_map { |x| x.respond_to?(:items) ? x.items : [] }
          w = word.downcase
          pool.find { |i| s.reservation(i)&.[]("master") && (i.name.downcase.include?(w) || Array(i.respond_to?(:keywords) ? i.keywords : []).include?(w)) } or
            ctx.fail!("No loot called #{word} waits to be handed out here.")
        end

        def loot_view(ctx, s, p)
          f = fmt(ctx)
          parts = [f.header("Party loot", s.loot_words(s.loot_method(p)))]
          parts << "Master looter: #{s.master_of(p)&.name}" if s.loot_method(p) == "master"
          rolls = s.rolls_for(p)
          unless rolls.empty?
            parts << f.table(rolls.map { |r| ["##{r['n']}", r["name"], (r["answers"][ctx.actor.id] || "-"), "#{(r['until'] - s.now).round}s"] },
                             headers: %w[Roll Item You Left])
          end
          parts << f.hint("Methods: #{Array(s.lp['methods']).join(', ')}. '#{s.cmd('loot')} <method>' (#{s.needed('loot')}).")
          f.lines(*parts)
        end

        def rewards(ctx, s, word)
          p = s.require_party!(ctx.actor)
          return s.set_reward_method(ctx.actor, word) unless word.to_s.strip.empty?

          ctx.reply("Rewards are shared by #{s.report_method(p)}. Methods: #{Array(s.rp['methods']).join(', ')}.")
        end

        def privacy(ctx, s, words)
          p = s.require_party!(ctx.actor)
          m = p.member(ctx.actor.id)
          ctx.fail!("Usage: #{s.cmd('privacy')} location on|off") unless words.first.to_s.downcase == "location" && %w[on off].include?(words[1].to_s.downcase)
          if words[1].downcase == "on"
            m.privacy.delete("location")
          else
            m.privacy["location"] = false
          end
          s.dirty!(p)
          ctx.reply(words[1].downcase == "on" ? "Your party can see where you are." : "Your party no longer sees where you are.")
        end
      end
    end
  end
end
