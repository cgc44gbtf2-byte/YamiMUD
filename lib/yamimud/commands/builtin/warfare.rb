# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Faction warfare (docs/WARFARE.md#commands): `faction`, `diplomacy`,
      # `war`, and for staff `waradmin`. Names and extra aliases are config
      # (warfare.commands, warfare.aliases). Every check is the warfare
      # system's own: these commands only parse and show.
      module WarfareCommands
        module_function

        DEFAULTS = { "faction" => [], "diplomacy" => %w[diplo], "war" => %w[wars], "waradmin" => [] }.freeze

        FACTION_WORDS = %w[info list create join apply invite accept decline applications approve reject leave kick rank ranks promote
                           demote leader members treasury hq announce say history supplies deposit dissolve].freeze
        DIPLO_WORDS = %w[status states propose accept reject cancel proposals].freeze
        WAR_WORDS = %w[list info declare join surrender peace objectives capture siege repair fortify deliver supplies contribution
                       rankings history territory scout rules].freeze

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          @names = names
          r.register(names["faction"], aliases: al.("faction"), priority: 0, category: "warfare",
                                       usage: "#{names['faction']} [#{FACTION_WORDS.join('|')}] ...",
                                       help: "Factions: found or join one, ranks and their permissions, invitations and applications, " \
                                             "the treasury, headquarters, announcements and talk. '#{names['faction']}' alone shows yours.") { |ctx| faction(ctx) }
          r.register(names["diplomacy"], aliases: al.("diplomacy"), priority: 0, category: "warfare",
                                         usage: "#{names['diplomacy']} [#{DIPLO_WORDS.join('|')}] ...",
                                         help: "Diplomacy between factions: where yours stands with every other, proposals of " \
                                               "friendship, alliance, pacts and ceasefires, and their answers.") { |ctx| diplomacy(ctx) }
          r.register(names["war"], aliases: al.("war"), priority: 0, category: "warfare",
                                   usage: "#{names['war']} [#{WAR_WORDS.join('|')}] ...",
                                   help: "Wars between factions: declaring and joining them, objectives and their capture, sieges and " \
                                         "repairs, supplies, your contribution, rankings and history.") { |ctx| war(ctx) }
          r.register(names["waradmin"], aliases: al.("waradmin"), priority: 0, abbrev: false, category: "staff", capability: "admin",
                                        usage: "#{names['waradmin']} <end <war> <outcome> [side]|objective <id> <owner|none>|" \
                                               "relation <a> <b> <state>|supply <faction> <kind> <amount>|dissolve <faction>|tick|validate|audit [n]>",
                                        help: "Warfare as staff: end wars, set objectives, relations and supplies, dissolve " \
                                              "factions, run a tick, validate, read the audit (each change audited).") { |ctx| admin(ctx) }
        end

        def cmd_name(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.warfare
          ctx.fail!("There is no warfare in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        # "faction:<id>" anywhere picks which of your factions acts.
        def pick_faction(ctx, s, words)
          i = words.index { |w| w.start_with?("faction:") }
          word = i ? words.delete_at(i).delete_prefix("faction:") : nil
          f = s.primary_faction(ctx.actor, word)
          ctx.fail!("You belong to no faction ('#{cmd_name('faction')} list', '#{cmd_name('faction')} join <name>').") unless f
          f
        end

        def member_id(ctx, f, name)
          n = name.to_s.strip.downcase
          ctx.fail!("Whom?") if n.empty?
          hit = f["members"].find { |_, m| m["name"].downcase == n } || f["members"].find { |_, m| m["name"].downcase.start_with?(n) }
          hit ? hit[0] : ctx.fail!("Nobody called #{name} belongs to #{f['name']}.")
        end

        def online!(ctx, name)
          c = ctx.world.character(name.to_s)
          c&.online? ? c : ctx.fail!("#{name} isn't here to answer.")
        end

        # -- faction ----------------------------------------------------------------------------------

        def faction(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "info").downcase
          guarded(ctx) do
            case verb
            when "info", "show"
              f = w.empty? ? s.primary_faction(me) : s.faction!(w.join(" "))
              return list(ctx, s) unless f

              show(ctx, s.faction_text(f, me))
            when "list" then list(ctx, s)
            when "create", "found"
              type = nil
              if (i = w.index { |x| x.start_with?("type:") })
                type = w.delete_at(i).delete_prefix("type:")
              end
              f = s.create_faction!(me, w.join(" "), type: type)
              ctx.reply("You found #{f['name']} and lead it. ('#{cmd_name('faction')}' shows it.)")
            when "join", "apply"
              name, msg = w.join(" ").split(/\s*:\s*/, 2)
              f = s.faction!(name)
              r = s.apply!(me, f, msg)
              ctx.reply(r == :applied ? "You ask to join #{f['name']}." : "You join #{f['name']}.")
            when "invite"
              f = pick_faction(ctx, s, w)
              t = online!(ctx, w.join(" "))
              s.invite!(me, f, t)
              ctx.reply("You invite #{t.name} to join #{f['name']}.")
            when "accept"
              f = s.faction!(w.join(" "))
              s.accept_invite!(me, f)
              ctx.reply("You join #{f['name']}.")
            when "decline"
              f = s.faction!(w.join(" "))
              s.decline_invite!(me, f)
              ctx.reply("You decline #{f['name']}'s invitation.")
            when "applications"
              f = pick_faction(ctx, s, w)
              apps = f["applications"]
              return ctx.reply("Nobody asks to join #{f['name']}.") if apps.empty?

              show(ctx, (["Asking to join #{f['name']}:"] + apps.map { |_, a| "  #{a['name']}#{a['message'].to_s.empty? ? '' : ": #{a['message']}"}" }).join("\n"))
            when "approve", "reject"
              f = pick_faction(ctx, s, w)
              n = w.join(" ").downcase
              cid = f["applications"].find { |_, a| a["name"].downcase.start_with?(n) }&.first or ctx.fail!("Nobody called #{n} asks to join.")
              if verb == "approve"
                s.approve!(me, f, cid)
                ctx.reply("You let #{f.dig('members', cid, 'name')} into #{f['name']}.")
              else
                a = s.reject!(me, f, cid)
                ctx.reply("You turn #{a['name']} away.")
              end
            when "leave"
              f = pick_faction(ctx, s, w)
              s.leave!(me, f)
              ctx.reply("You leave #{f['name']}.")
            when "kick", "remove", "expel"
              f = pick_faction(ctx, s, w)
              m = s.kick!(me, f, member_id(ctx, f, w.join(" ")))
              ctx.reply("#{m['name']} no longer belongs to #{f['name']}.")
            when "promote", "demote", "rank"
              f = pick_faction(ctx, s, w)
              return rank_words(ctx, s, f, w) if verb == "rank" && %w[define set remove].include?(w.first.to_s.downcase)

              rid = w.pop or ctx.fail!("Usage: #{cmd_name('faction')} #{verb} <member> <rank>")
              m = s.set_rank!(me, f, member_id(ctx, f, w.join(" ")), rid)
              ctx.reply("#{m['name']} is now #{s.rank_def(f, m['rank'])['name']} of #{f['name']}.")
            when "ranks"
              f = pick_faction(ctx, s, w)
              show(ctx, (["Ranks of #{f['name']}:"] + s.ranks_of(f).map { |r| format("  %-12s level %4d  %s", r["name"], r["level"], r["permissions"].join(" ")) }).join("\n"))
            when "leader"
              f = pick_faction(ctx, s, w)
              m = s.transfer_leadership!(me, f, member_id(ctx, f, w.join(" ")))
              ctx.reply("#{m['name']} now leads #{f['name']}.")
            when "members", "who"
              f = w.empty? ? pick_faction(ctx, s, w) : s.faction!(w.join(" "))
              show(ctx, s.members_text(f))
            when "treasury" then treasury(ctx, s, w)
            when "hq", "headquarters"
              f = pick_faction(ctx, s, w)
              if w.first.to_s.downcase == "set"
                s.set_hq!(me, f, me.room)
                ctx.reply("#{f['name']}'s headquarters are now here.")
              else
                ctx.reply(f["hq"] ? "#{f['name']}'s headquarters: #{ctx.world.room(f['hq'])&.name || f['hq']}." : "#{f['name']} has no headquarters.")
              end
            when "announce"
              f = pick_faction(ctx, s, w)
              s.announce!(me, f, w.join(" "))
            when "say", "talk"
              f = pick_faction(ctx, s, w)
              s.faction_say!(me, f, w.join(" "))
            when "history"
              f = w.empty? ? pick_faction(ctx, s, w) : s.faction!(w.join(" "))
              show(ctx, (["History of #{f['name']}:"] + f["history"].last(30).reverse.map { |h| "  #{Time.at(h['t'].to_i).utc.strftime('%Y-%m-%d %H:%M')} #{h['event'].tr('_', ' ')} #{h.except('t', 'event').map { |k, v| "#{k}=#{v}" }.join(' ')}" }).join("\n"))
            when "supplies"
              f = pick_faction(ctx, s, w)
              return ctx.reply("#{f['name']} keeps no supplies.") if f["supplies"].empty?

              show(ctx, (["Supplies of #{f['name']}#{f['shortage'] ? ' {red}(short){x}' : ''}:"] + f["supplies"].map { |k, v| format("  %-20s %10.1f", s.supply_name(k), v) }).join("\n"))
            when "deposit"
              f = pick_faction(ctx, s, w)
              item = ctx.actor.items.find { |i| i.matches?(w.join(" ")) } || ctx.fail!("You carry no #{w.join(' ')}.")
              sup, n = s.deposit_supplies!(me, f, item)
              ctx.reply("You hand in #{item.name}: #{n} #{sup.name} for #{f['name']}.")
            when "dissolve", "disband"
              f = pick_faction(ctx, s, w)
              ctx.fail!("This ends #{f['name']} for good: '#{cmd_name('faction')} dissolve confirm'.") unless w.include?("confirm")
              s.dissolve!(me, f, why: "dissolved by #{me.name}")
              ctx.reply("#{f['name']} is no more.")
            else ctx.fail!("Usage: #{cmd_name('faction')} [#{FACTION_WORDS.join('|')}]")
            end
          end
        end

        def list(ctx, s)
          rows = s.factions.sort_by { |f| [-f["members"].size, f["name"]] }
          return ctx.reply("There are no factions.") if rows.empty?

          show(ctx, (["{bwhite}Factions{x}"] + rows.map do |f|
            format("  %-26s %4d %-7s  %-8s %s", f["name"], f["members"].size, f["members"].size == 1 ? "member" : "members", f["origin"], f["open"] ? "open" : (f["npc"] ? "npc" : ""))
          end).join("\n"))
        end

        # rank define <id> <level> [perm,perm...] [Name...] | rank remove <id>
        def rank_words(ctx, s, f, w)
          sub = w.shift.downcase
          if sub == "remove"
            r = s.remove_rank!(ctx.actor, f, w.first)
            return ctx.reply("#{f['name']} has no #{r['name']} rank any more.")
          end
          id = w.shift or ctx.fail!("Usage: #{cmd_name('faction')} rank define <id> <level> [permission,...] [name]")
          level = Integer(w.shift.to_s, exception: false) or ctx.fail!("A rank's level is a number.")
          perms = w.first.to_s.include?(",") || Warfare::PERMISSIONS.include?(w.first.to_s) ? w.shift.split(",") : []
          r = s.define_rank!(ctx.actor, f, id, name: w.empty? ? nil : w.join(" "), level: level, permissions: perms)
          ctx.reply("#{f['name']}'s #{r['name']} rank: level #{r['level']}, #{r['permissions'].empty? ? 'no permissions' : r['permissions'].join(', ')}.")
        end

        def treasury(ctx, s, w)
          f = pick_faction(ctx, s, w)
          sub = w.shift.to_s.downcase
          amount = w.shift.to_i
          case sub
          when "deposit", "pay"
            bal = s.treasury_deposit!(ctx.actor, f, amount, w.first)
            ctx.reply("You pay #{amount} into #{f['name']}'s treasury (#{bal}).")
          when "withdraw", "take"
            bal = s.treasury_withdraw!(ctx.actor, f, amount, w.first)
            ctx.reply("You take #{amount} from #{f['name']}'s treasury (#{bal} left).")
          else
            ctx.reply("#{f['name']}'s treasury holds #{s.treasury_balance(f['id'])}.")
          end
        end

        # -- diplomacy -------------------------------------------------------------------------------

        def diplomacy(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "status").downcase
          guarded(ctx) do
            case verb
            when "status", "list"
              f = pick_faction(ctx, s, w)
              rows = s.diplomacy_of(f["id"])
              lines = ["{bwhite}#{f['name']} and the others{x}"]
              rows.each { |d| lines << format("  %-26s %-20s%s", d["name"], s.state_def(d["state"]).name, d["until"] ? " until #{Time.at(d['until'].to_i).utc.strftime('%m-%d %H:%M')}" : "") }
              props = s.proposals_for(f["id"])
              lines << "Proposals:" unless props.empty?
              props.each { |p| lines << "  #{p['id']}: #{s.faction_name(p['from'])} offers #{s.faction_name(p['to'])} #{s.state_def(p['state']).name.downcase}#{p['terms']&.[]('pay') ? " (paying #{p['terms']['pay']['amount']})" : ''}" }
              show(ctx, lines.join("\n"))
            when "states"
              show(ctx, (["Diplomatic states:"] + s.defs.all(:state).values.reject { |x| x["war"] }.map { |x| format("  %-16s %-8s %s", x.id, x["relation"], x["proposal"] ? "by agreement" : "declared") }).join("\n"))
            when "proposals"
              f = pick_faction(ctx, s, w)
              props = s.proposals_for(f["id"])
              ctx.reply(props.empty? ? "No proposals." : props.map { |p| "#{p['id']}: #{s.faction_name(p['from'])} -> #{s.faction_name(p['to'])}: #{p['state']}" }.join("\n"))
            when "propose", "offer", "declare"
              f = pick_faction(ctx, s, w)
              pay = nil
              if (i = w.index("pay"))
                pay = { "amount" => w[i + 1].to_i }
                w.slice!(i, 2)
              end
              hours = nil
              if (i = w.index { |x| x.match?(/\A\d+(\.\d+)?h\z/) })
                hours = w.delete_at(i).to_f
              end
              state = w.pop or ctx.fail!("Usage: #{cmd_name('diplomacy')} propose <faction> <state> [<hours>h] [pay <amount>]")
              other = s.faction!(w.join(" "))
              r = s.propose!(me, f, other, state, hours: hours, pay: pay)
              ctx.reply(r["id"] ? "#{f['name']} proposes #{s.state_def(r['state']).name.downcase} to #{other['name']} (#{r['id']})." : "#{f['name']} is now #{s.state_def(r['state']).name.downcase} towards #{other['name']}.")
            when "accept"
              p = s.accept_proposal!(me, w.first.to_s)
              ctx.reply("Agreed: #{s.faction_name(p['from'])} and #{s.faction_name(p['to'])} are #{s.state_def(p['state']).name.downcase}.")
            when "reject"
              p = s.reject_proposal!(me, w.first.to_s)
              ctx.reply("You turn down #{s.faction_name(p['from'])}'s proposal.")
            when "cancel"
              p = s.cancel_proposal!(me, w.first.to_s)
              ctx.reply("You withdraw the proposal to #{s.faction_name(p['to'])}.")
            else ctx.fail!("Usage: #{cmd_name('diplomacy')} [#{DIPLO_WORDS.join('|')}]")
            end
          end
        end

        # -- war ----------------------------------------------------------------------------------------

        def war(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "list").downcase
          guarded(ctx) do
            case verb
            when "list", "status"
              wars = s.live_wars
              return ctx.reply("No war is being fought. ('#{cmd_name('war')} history' for those that were.)") if wars.empty?

              show(ctx, wars.map { |x| s.war_text(x, me) }.join("\n\n"))
            when "info", "show" then show(ctx, s.war_text(war_arg(ctx, s, w), me))
            when "declare"
              f = pick_faction(ctx, s, w)
              rule = nil
              if (i = w.index { |x| x.start_with?("rule:") })
                rule = w.delete_at(i).delete_prefix("rule:")
              end
              x = s.declare!(me, f, s.faction!(w.join(" ")), rule)
              ctx.reply("War is declared (#{x['id']}).")
            when "join"
              f = pick_faction(ctx, s, w)
              side = %w[attackers defenders].include?(w.last.to_s) ? w.pop : nil
              x = s.join_war!(me, f, war_arg(ctx, s, w), side)
              ctx.reply("#{f['name']} joins #{x['name']}.")
            when "surrender"
              f = pick_faction(ctx, s, w)
              x = s.surrender!(me, f, war_arg(ctx, s, w))
              ctx.reply("#{f['name']} surrenders#{s.live_war?(x) ? ' and leaves the war' : ''}.")
            when "peace", "ceasefire"
              f = pick_faction(ctx, s, w)
              x = war_arg(ctx, s, w.first(1))
              state = verb == "ceasefire" ? "ceasefire" : (w[1] || s.peace_state(s.rule_of(x)))
              side = s.side_of(x, f["id"]) or ctx.fail!("#{f['name']} doesn't fight in that war.")
              foe = s.faction(x.dig("sides", s.other_side(side), "leader"))
              p = s.propose!(me, f, foe, state)
              ctx.reply("#{f['name']} offers #{foe['name']} #{s.state_def(state).name.downcase} (#{p['id']}).")
            when "objectives", "objective"
              x = w.empty? ? s.live_wars.find { |y| s.factions_of(me).any? { |fid| s.side_of(y, fid) } } : war_arg(ctx, s, w)
              here = s.objectives_at(me.room)
              lines = []
              lines += here.map { |d| "Here: #{s.objective_line(d)}" }
              lines += s.objectives_in(x).map { |d| "  #{s.objective_line(d)}" } if x
              ctx.reply(lines.empty? ? "No objectives in play here." : lines.join("\n"))
            when "capture", "take"
              d = s.find_objective(w.join(" "), room: me.room) or ctx.fail!("There is no objective here.")
              s.start_capture!(me, d)
              ctx.reply("You set about taking #{d.name}: stay here.")
            when "siege", "bombard"
              item = me.items.find { |i| i.matches?(w.last.to_s) } || ctx.fail!("Usage: #{cmd_name('war')} siege <objective> <siege equipment>")
              d = s.find_objective(w[0...-1].join(" "), room: me.room) or ctx.fail!("Which objective?")
              left = s.siege!(me, d, item)
              ctx.reply("#{item.name} strikes #{d.name} (#{left} left).")
            when "repair"
              d = s.find_objective(w.join(" "), room: me.room) or ctx.fail!("There is no objective here.")
              left = s.repair!(me, d)
              ctx.reply("You repair #{d.name} (#{left}/#{s.objective_state(d.id)['max']}).")
            when "fortify", "reinforce"
              d = s.find_objective(w.join(" "), room: me.room) or ctx.fail!("There is no objective here.")
              max = s.fortify!(me, d)
              ctx.reply("#{d.name} is fortified (#{max}).")
            when "deliver"
              kind = w.shift or ctx.fail!("Usage: #{cmd_name('war')} deliver <supply> <amount> [objective]")
              amount = w.shift.to_f
              d = s.find_objective(w.join(" "), room: me.room) or ctx.fail!("There is no objective here.")
              n = s.deliver!(me, d, kind, amount)
              ctx.reply("You deliver #{n} #{s.supply_name(kind)} to #{d.name}.")
            when "supplies", "supply"
              f = pick_faction(ctx, s, w)
              ctx.reply(f["supplies"].empty? ? "#{f['name']} keeps no supplies." : f["supplies"].map { |k, v| "#{s.supply_name(k)}: #{v.floor}" }.join(", "))
            when "contribution", "score"
              x = w.empty? ? s.live_wars.find { |y| y["contrib"][me.id] } : war_arg(ctx, s, w)
              ctx.fail!("You fight in no war.") unless x
              show(ctx, s.contribution_text(x, me))
            when "rankings", "top"
              show(ctx, s.rankings_text(w.empty? ? nil : war_arg(ctx, s, w)))
            when "history" then show(ctx, s.history_text)
            when "territory", "control"
              list = s.territories.at(me.room)
              return ctx.reply("No territory here.") if list.empty?

              show(ctx, list.map do |h|
                b = s.territory_brief(h)
                "#{h.name}: #{h.state}, held by #{h.controller ? s.territories.controller_name(h.controller) : 'nobody'}" \
                  "#{b['war'] ? " - contested in #{s.war(b['war'])['name']}" : ''}" \
                  "#{b['objectives'].empty? ? '' : "\n  " + b['objectives'].map { |o| "#{s.objective_def(o['id'])&.name}: #{o['state']} (#{o['owner'] ? s.faction_name(o['owner']) : 'nobody'})" }.join("\n  ")}"
              end.join("\n"))
            when "scout"
              x, seen = s.scout!(me)
              show(ctx, (["You look over the ground (#{x['name']}):"] + seen.map { |r| "  #{r['name']}: #{r['attackers']} attackers, #{r['defenders']} defenders#{r['objectives'].empty? ? '' : " - #{r['objectives'].join(', ')}"}" }).join("\n"))
            when "rules"
              show(ctx, (["Kinds of war:"] + s.defs.all(:rule).values.map { |r| "  #{r.id}: #{r.name} - prepare #{r['preparation_hours']} h, at most #{r['max_hours']} h#{r['schedule'].is_a?(Hash) ? ', in scheduled windows' : ''}" }).join("\n"))
            else ctx.fail!("Usage: #{cmd_name('war')} [#{WAR_WORDS.join('|')}]")
            end
          end
        end

        def war_arg(ctx, s, w)
          word = w.join(" ")
          if word.empty?
            x = s.live_wars.find { |y| s.factions_of(ctx.actor).any? { |fid| s.side_of(y, fid) } }
            return x || ctx.fail!("Which war? ('#{cmd_name('war')} list')")
          end
          s.war!(word)
        end

        # -- staff --------------------------------------------------------------------------------------

        def admin(ctx)
          s = sys(ctx)
          w = ctx.args.to_s.split
          verb = (w.shift || "").downcase
          by = ctx.actor
          guarded(ctx) do
            case verb
            when "end"
              x = s.war!(w.shift.to_s)
              outcome = (w.shift || "cancelled").to_s
              ctx.fail!("Outcomes: #{Warfare::WAR_OUTCOMES.join(', ')}") unless Warfare::WAR_OUTCOMES.include?(outcome)
              s.end_war!(x, outcome: outcome, winner: %w[attackers defenders].include?(w.first) ? w.first : nil, why: "ended by staff", by: by)
              ctx.reply("#{x['name']} ended (#{outcome}).")
            when "objective"
              d = s.objective_def(w.shift.to_s) or ctx.fail!("No such objective.")
              owner = w.shift.to_s
              st = s.objective_state(d.id)
              st["owner"] = owner == "none" ? nil : s.faction!(owner)["id"]
              st["progress"] = 0.0
              st["state"] = (w.shift || (st["owner"] ? "controlled" : "neutral")).to_s
              st["durability"] = st["max"]
              s.state_dirty!
              s.audit!(:objective_set, by: by, objective: d.id, owner: st["owner"], state: st["state"])
              ctx.reply("#{d.name}: #{st['state']}, #{st['owner'] || 'nobody'}.")
            when "relation"
              a = s.faction!(w.shift.to_s)
              b = s.faction!(w.shift.to_s)
              state = w.shift.to_s
              ctx.fail!("No such state.") unless s.defs.state(state) && !s.defs.state(state)["war"]
              s.set_state!(a["id"], b["id"], state, by: by)
              ctx.reply("#{a['name']} and #{b['name']}: #{state}.")
            when "supply"
              f = s.faction!(w.shift.to_s)
              kind = w.shift.to_s
              ctx.fail!("No supply #{kind}.") unless s.supply_def(kind)
              s.add_supplies!(f, kind, w.shift.to_f, why: "staff", by: by)
              s.audit!(:supply_set, by: by, faction: f["id"], supply: kind)
              ctx.reply("#{f['name']} now has #{f['supplies'][kind]} #{kind}.")
            when "dissolve"
              f = s.faction!(w.join(" "))
              s.dissolve!(nil, f, why: "dissolved by staff (#{by.name})")
              s.audit!(:faction_dissolved, by: by, faction: f["id"])
              ctx.reply("#{f['name']} is dissolved.")
            when "tick"
              s.tick!
              ctx.reply("Warfare tick done (#{s.stats_h['last_tick_ms']} ms).")
            when "validate"
              list = s.validate
              ctx.reply(list.empty? ? "Warfare: no problems." : list.map { |p| "#{p['level']}: #{p['text']}" }.join("\n"))
            when "audit"
              show(ctx, s.audit_log((w.first || 30).to_i).map { |e| "#{Time.at(e['t'].to_i).utc.strftime('%m-%d %H:%M')} #{e['event']} by #{e['by']} #{e.except('t', 'event', 'by').map { |k, v| "#{k}=#{v}" }.join(' ')}" }.join("\n"))
            else ctx.fail!("Usage: waradmin <end|objective|relation|supply|dissolve|tick|validate|audit> ...")
            end
          end
        end
      end
    end
  end
end
