# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Achievements, titles, records and leaderboards
      # (docs/ACHIEVEMENTS.md#commands): `achievements`, `achievement`,
      # `titles`, `title`, `records`, `leaderboards`, `leaderboard`,
      # `halloffame`, and for staff `achadmin`. Names and extra aliases are
      # config (achievements.commands, achievements.aliases). Every check
      # is the system's own: these commands only parse and show.
      module AchievementCommands
        module_function

        DEFAULTS = { "achievements" => %w[achieve], "achievement" => [], "titles" => [], "title" => [], "records" => [],
                     "leaderboards" => %w[rankings], "leaderboard" => %w[ranking], "halloffame" => %w[hof], "achadmin" => [] }.freeze

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          @names = names
          cat = "statistics"
          r.register(names["achievements"], aliases: al.("achievements"), priority: 0, category: cat,
                                            usage: "#{names['achievements']} [completed|progress|<category>]",
                                            help: "Your achievements: an overview, those you have earned, those under way, or one category.") { |ctx| achievements(ctx) }
          r.register(names["achievement"], aliases: al.("achievement"), priority: 0, abbrev: false, category: cat,
                                           usage: "#{names['achievement']} <name>",
                                           help: "One achievement: what it asks, how far along you are, what it gives.") { |ctx| achievement(ctx) }
          r.register(names["titles"], aliases: al.("titles"), priority: 0, category: cat, usage: "#{names['titles']} [all]",
                                      help: "The titles you hold, or every title there is to earn.") { |ctx| titles(ctx) }
          r.register(names["title"], aliases: al.("title"), priority: 0, abbrev: false, category: cat,
                                     usage: "#{names['title']} <equip <name>|unequip|give <player> <name>>",
                                     help: "Wear one of your titles with your name, take it off, or pass on a title that can be passed on.") { |ctx| title(ctx) }
          r.register(names["records"], aliases: al.("records"), priority: 0, category: cat, usage: "#{names['records']} [<category>]",
                                       help: "Your records: for all time, this week, this month and this season.") { |ctx| records(ctx) }
          r.register(names["leaderboards"], aliases: al.("leaderboards"), priority: 0, category: cat,
                                            usage: "#{names['leaderboards']} [privacy on|off]",
                                            help: "Every leaderboard, who leads it and where you stand; or hide your standings from others.") { |ctx| leaderboards(ctx) }
          r.register(names["leaderboard"], aliases: al.("leaderboard"), priority: 0, abbrev: false, category: cat,
                                           usage: "#{names['leaderboard']} <name> [page]", help: "One leaderboard, a page at a time.") { |ctx| leaderboard(ctx) }
          r.register(names["halloffame"], aliases: al.("halloffame"), priority: 0, category: cat,
                                          usage: "#{names['halloffame']} [firsts|unique|records|seasons|legacies|feats] [page]",
                                          help: "The hall of fame: world-firsts, unique feats, records held, seasons past, legacies.") { |ctx| halloffame(ctx) }
          r.register(names["achadmin"], aliases: al.("achadmin"), priority: 0, abbrev: false, category: "staff", capability: "admin",
                                        usage: "#{names['achadmin']} <status|validate|audit [n]|show <player>|grant <player> <achievement> [note]|" \
                                               "revoke <player> <achievement> [note]|pending|approve <id> [note]|deny <id> [note]|" \
                                               "title grant|revoke|force <player> <title>|record set|add <player> <record> <n>|" \
                                               "season start <id or name>|season end|hall add <player> <text>|hall remove <id>|" \
                                               "legacy <player> [note]|retry <player> [operation]|check <player>|rebuild|tick>",
                                        help: "Achievements as staff: granting and revoking achievements and titles, reviewing those that " \
                                              "await approval, records, seasons, the hall of fame and legacies (each change audited).") { |ctx| admin(ctx) }
        end

        def cmd(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.achievements
          ctx.fail!("Nothing is kept on record in this world.") unless s.active?
          s.command_names = @names if @names
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        def achievements(ctx)
          s = sys(ctx)
          guarded(ctx) { show(ctx, s.show_achievements(ctx.actor, ctx.args)) }
        end

        def achievement(ctx)
          s = sys(ctx)
          word = ctx.args.to_s.strip
          ctx.usage! if word.empty?
          adef = s.defs.find(:achievement, word)
          # (a secret one can't be found by guessing its name)
          ctx.fail!("There is no achievement called #{word}.") unless adef && (!adef["secret"] || s.earned?(ctx.actor, adef.id))
          guarded(ctx) { show(ctx, s.show_achievement(ctx.actor, adef)) }
        end

        def titles(ctx)
          s = sys(ctx)
          show(ctx, s.show_titles(ctx.actor, all: ctx.arg(0).to_s.downcase == "all"))
        end

        def title(ctx)
          s = sys(ctx)
          sub = ctx.arg(0).to_s.downcase
          rest = ctx.args.to_s.split(" ", 2)[1].to_s.strip
          guarded(ctx) do
            case sub
            when "equip", "wear", "use", "set"
              ctx.usage! if rest.empty?
              t = s.equip_title!(ctx.actor, rest)
              ctx.reply("You are now known as #{s.decorated_name(ctx.actor)}.#{Array(t['effects']).empty? ? '' : ' (This title has effects while worn.)'}")
            when "unequip", "remove", "off", "none", "clear"
              s.unequip_title!(ctx.actor)
              ctx.reply("You wear no title.")
            when "give", "transfer"
              who, word = rest.split(" ", 2)
              ctx.usage! if word.to_s.strip.empty?
              to = ctx.world.character(who.to_s)
              ctx.fail!("#{who} isn't here.") unless to
              t = s.transfer_title!(ctx.actor, word, to)
              ctx.reply("You pass the title #{s.title_shown(t)} to #{to.name}.")
            when "" then show(ctx, s.show_titles(ctx.actor))
            else ctx.usage!
            end
          end
        end

        def records(ctx)
          s = sys(ctx)
          guarded(ctx) { show(ctx, s.show_records(ctx.actor, ctx.args)) }
        end

        def leaderboards(ctx)
          s = sys(ctx)
          if ctx.arg(0).to_s.downcase == "privacy"
            on = case ctx.arg(1).to_s.downcase
                 when "on", "hide", "hidden" then true
                 when "off", "show", "shown" then false
                 else ctx.usage!
                 end
            s.set_privacy!(ctx.actor, on)
            return ctx.reply(on ? "Your standings are hidden from others: you appear on no leaderboard." : "Your standings are shown on the leaderboards.")
          end
          return leaderboard(ctx) unless ctx.args.to_s.strip.empty?

          show(ctx, s.show_boards(ctx.actor))
        end

        def leaderboard(ctx)
          s = sys(ctx)
          words = ctx.args.to_s.strip.split
          return show(ctx, s.show_boards(ctx.actor)) if words.empty?

          page = words.size > 1 && words.last.match?(/\A\d+\z/) ? words.pop.to_i : 1
          word = words.join(" ")
          b = s.defs.find(:leaderboard, word)
          b ||= s.defs.sorted(:leaderboard).find { |x| x["category"].to_s == word.downcase.tr(" ", "_") }
          ctx.fail!("There is no leaderboard called #{word} ('#{cmd('leaderboards')}').") unless b && s.board_visible?(b, ctx.actor)
          show(ctx, s.show_board(ctx.actor, b, page))
        end

        def halloffame(ctx)
          s = sys(ctx)
          guarded(ctx) { show(ctx, s.show_hall(ctx.actor, ctx.arg(0), (ctx.arg(1) || 1).to_i)) }
        end

        # -- staff ---------------------------------------------------------------------------------

        # A player by name: there, or as last known (their document).
        def who!(ctx, s, name)
          ctx.usage! if name.to_s.empty?
          c = ctx.world.character(name.to_s)
          return c if c

          s.subject_named(name) || ctx.fail!("Nothing is on record for anyone called #{name}.")
        end

        def name_of(who) = who.is_a?(Hash) ? who["name"] : who.name

        def admin(ctx)
          s = sys(ctx)
          by = ctx.actor
          words = ctx.args.to_s.strip.split
          sub = words.shift.to_s.downcase
          f = s.fmt_for(by)
          guarded(ctx) do
            case sub
            when "", "status"
              st = s.stats_h
              show(ctx, f.lines(f.header("Achievements"), f.kv(st.map { |k, v| [k.tr("_", " ").capitalize, v.to_s] })))
            when "validate"
              list = s.validate
              ctx.reply(list.empty? ? "Nothing is wrong." : list.map { |p| "#{p['level']}: #{p['text']}" }.join("\n"))
            when "audit"
              log = s.audit_log((words[0] || 20).to_i)
              show(ctx, log.empty? ? "The audit is empty." : log.map { |e| "#{Time.at(e['t']).utc.strftime('%Y-%m-%d %H:%M')} #{e['event']} by #{e['by']} #{e.except('t', 'event', 'by').map { |k, v| "#{k}=#{v}" }.join(' ')}" }.join("\n"))
            when "show"
              who = who!(ctx, s, words[0])
              doc = who.is_a?(Hash) ? who : s.doc_for(who)
              v = s.subject_view(doc)
              show(ctx, f.lines(f.header(v["name"], "#{v['points']} points"),
                                f.kv([["Subject", v["id"]], ["Account", v["account"].to_s], ["Excluded from rankings", v["excluded"] ? "yes" : "no"],
                                      ["Hidden by choice", v["private"] ? "yes" : "no"], ["Title worn", v["title"].to_s],
                                      ["Achievements", v["achievements"].map { |a| "#{a['id']}#{a['n'].to_i > 1 ? " x#{a['n']}" : ''}" }.join(", ")],
                                      ["Titles", v["titles"].map { |t| t["id"] }.join(", ")],
                                      ["Rewards owed", v["owed"].map { |r| "#{r['op']} (#{r['state']}, #{r['tries']} tries#{r['error'] ? ": #{r['error']}" : ''})" }.join("; ")]]),
                                s.show_records(by, nil, cdoc: doc, own: true)))
            when "grant", "revoke"
              who = who!(ctx, s, words.shift)
              adef = s.defs.find(:achievement, words.shift.to_s) or ctx.fail!("There is no such achievement (use its id).")
              note = words.join(" ")
              if sub == "grant"
                s.grant_achievement!(by, who, adef, note: note)
                ctx.reply("#{name_of(who)} now has #{adef.name}.")
              else
                s.revoke_achievement!(by, who, adef, note: note)
                ctx.reply("#{adef.name} is taken from #{name_of(who)}.")
              end
            when "pending"
              list = s.pending
              ctx.reply(list.empty? ? "Nothing awaits review." : list.map { |p| "#{p['id']}  #{p['name']}: #{s.defs.achievement(p['achievement'])&.name || p['achievement']} (#{s.date(p['t'])})" }.join("\n"))
            when "approve"
              ctx.usage! if words.empty?
              id = words.shift
              s.approve!(by, id, note: words.join(" "))
              ctx.reply("Approved.")
            when "deny"
              ctx.usage! if words.empty?
              id = words.shift
              s.deny!(by, id, note: words.join(" "))
              ctx.reply("Denied.")
            when "title"
              verb = words.shift.to_s.downcase
              who = who!(ctx, s, words.shift)
              t = s.defs.find(:title, words.join(" ")) or ctx.fail!("There is no such title.")
              case verb
              when "grant"
                got = s.grant_title!(who, t.id, by: by)
                ctx.reply(got ? "#{name_of(who)} now holds #{t.name}." : "#{name_of(who)} holds #{t.name} already.")
              when "revoke", "force"
                s.revoke_title!(by, who, t.id, force: verb == "force")
                ctx.reply("#{t.name} is taken from #{name_of(who)}.")
              else ctx.usage!
              end
            when "record"
              verb = words.shift.to_s.downcase
              ctx.usage! unless %w[set add].include?(verb) && words.size >= 3
              who = who!(ctx, s, words.shift)
              r = s.defs.find(:record, words.shift) or ctx.fail!("There is no such record.")
              n = Float(words.shift, exception: false) or ctx.fail!("A record is a number.")
              n = n.round if n == n.round
              v = s.admin_record!(by, who, r.id, n, add: verb == "add")
              ctx.reply("#{name_of(who)}: #{r.name} is now #{s.num(v)}.")
            when "season"
              verb = words.shift.to_s.downcase
              case verb
              when "start"
                ctx.usage! if words.empty?
                word = words.join(" ")
                sdef = s.defs.find(:season, word)
                se = sdef ? s.start_season!(by, sdef.id) : s.start_season!(by, nil, name: word)
                ctx.reply("The season #{se['name']} begins.")
              when "end"
                se = s.end_season!(by)
                ctx.reply("The season #{se['name']} is over.")
              else
                se = s.season
                ctx.reply(se ? "#{se['name']} (#{se['key']}) since #{s.date(se['started'])}#{se['ends'] ? ", until #{s.date(se['ends'])}" : ''}." : "No season is running.")
              end
            when "hall"
              verb = words.shift.to_s.downcase
              case verb
              when "add"
                who = who!(ctx, s, words.shift)
                e = s.hall_add!(by, who, words.join(" "))
                ctx.reply("Written into the hall (#{e['id']}).")
              when "remove"
                ctx.usage! if words.empty?
                e = s.hall_remove!(by, words[0])
                ctx.reply("Removed from the hall: #{e['name']}: #{e['text']}")
              else
                list = s.hall.first(30)
                ctx.reply(list.empty? ? "The hall stands empty." : list.map { |h| "#{h['id']}  #{h['kind']}  #{s.hall_line(h)}" }.join("\n"))
              end
            when "legacy"
              who = who!(ctx, s, words.shift)
              e = s.legacy!(by, who, note: words.join(" "))
              ctx.reply("#{e['name']} is remembered in the hall (#{e['id']}).")
            when "retry"
              who = who!(ctx, s, words.shift)
              n = s.retry_owed!(by, who, op: words.first)
              ctx.reply("Retried #{n} reward part#{n == 1 ? '' : 's'} owed to #{name_of(who)}.")
            when "check"
              who = who!(ctx, s, words.shift)
              ctx.fail!("#{name_of(who)} isn't in the game.") unless who.is_a?(Character)
              s.check!(who)
              s.sample!(who)
              ctx.reply("#{who.name} has been looked at again.")
            when "rebuild"
              n = s.rebuild_boards!(by)
              ctx.reply("The leaderboards are rebuilt (#{n} values read).")
            when "tick"
              s.tick!
              ctx.reply("Achievements ticked (#{s.stats_h['last_tick_ms']} ms).")
            else ctx.usage!
            end
          end
        end
      end
    end
  end
end
