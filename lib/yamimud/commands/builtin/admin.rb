# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Administration. Deliberately absent: any form of "eval". Code reaches
      # the engine only through content packs on disk.
      module Admin
        module_function

        def register(r)
          opts = { capability: "admin", category: "admin" }

          r.register("users", **opts, help: "List connections with host and idle time.") do |ctx|
            now = Time.now
            rows = ctx.engine.sessions.values.map do |s|
              info = s.protocols&.info || {}
              [s.connection.id, s.account&.name || "-", s.character&.name || "-", s.host,
               s.connection.tls? ? "tls" : "telnet", info[:client] || "-",
               Views.duration(now - s.connection.last_input_at), s.state_name]
            end
            ctx.reply(Views.table(rows, %w[id account character host via client idle state]))
          end

          r.register("transfer", **opts, usage: "transfer <player> [room ref]",
                                 help: "Move a player to you or to a room.") do |ctx|
            ctx.require_args!
            target = ctx.world.character(ctx.arg(0)) or ctx.fail!("No such player online.")
            dest = ctx.arg(1) ? ctx.world.room(ctx.arg(1)) : ctx.room
            ctx.fail!("No such room.") unless dest
            target.room&.broadcast("#{target.pn} is pulled away.", except: target)
            ctx.world.move_actor(target, dest, silent: true)
            dest.broadcast("#{target.pn} appears.", except: target)
            target.send_text("You have been transferred by #{ctx.actor.name}.")
            target.send_text(Views.room(dest, target))
            ctx.reply("Transferred #{target.name} to #{dest.id}.")
          end

          r.register("setrole", **opts, usage: "setrole <account> <#{Permissions::ROLES.join('|')}>",
                                help: "Change an account's role.") do |ctx|
            ctx.require_args!(2)
            acct = ctx.engine.accounts.find(ctx.arg(0)) or ctx.fail!("No such account.")
            role = ctx.arg(1).downcase
            ctx.fail!("Unknown role.") unless Permissions.valid_role?(role)
            ctx.fail!("You cannot change your own role.") if acct.equal?(ctx.account)
            ctx.fail!("You may not do that.") unless Permissions.can_manage?(ctx.role, acct.role, role)

            old = acct.role
            acct.role = role
            ctx.engine.accounts.save(acct)
            Log.audit("ROLE #{ctx.account.name} changed #{acct.name}: #{old} -> #{role}")
            ctx.reply("#{acct.name} is now #{role}.")
            ctx.engine.sessions_for_account(acct).each { |s| s.send_line("{cyan}Your role is now #{role}.{x}") }
          end

          r.register("kick", **opts, usage: "kick <player>", help: "Disconnect a player (saving them).") do |ctx|
            ctx.require_args!
            target = ctx.world.character(ctx.arg(0)) or ctx.fail!("No such player online.")
            acct = target.session&.account
            ctx.fail!("You may not kick them.") if acct && !Permissions.can_manage?(ctx.role, acct.role)
            Log.audit("KICK #{ctx.actor.name} kicked #{target.name}")
            ctx.engine.force_quit(target, "You have been disconnected by an administrator.")
            ctx.reply("#{target.name} kicked.")
          end

          %w[ban unban].each do |verb|
            r.register(verb, **opts, usage: "#{verb} <account>", help: "#{verb.capitalize} an account.") do |ctx|
              ctx.require_args!
              acct = ctx.engine.accounts.find(ctx.arg(0)) or ctx.fail!("No such account.")
              ctx.fail!("You may not do that.") unless Permissions.can_manage?(ctx.role, acct.role)
              acct.banned = verb == "ban"
              ctx.engine.accounts.save(acct)
              Log.audit("#{verb.upcase} #{ctx.account.name} -> #{acct.name}")
              if acct.banned
                ctx.engine.sessions_for_account(acct).each do |s|
                  s.character ? ctx.engine.force_quit(s.character, "This account has been banned.") : s.close("Banned.")
                end
              end
              ctx.reply("#{acct.name} #{verb}ned.")
            end
          end

          r.register("announce", **opts, usage: "announce <message>", help: "Message every player.") do |ctx|
            ctx.require_args!
            ctx.engine.announce(ctx.args)
          end

          r.register("shutdown", **opts, abbrev: false, usage: "shutdown [seconds | now | cancel]",
                                 help: "Gracefully shut the server down (saving everything).") do |ctx|
            arg = ctx.arg(0)&.downcase
            if arg == "cancel"
              ctx.engine.cancel_shutdown ? ctx.reply("Shutdown cancelled.") : ctx.fail!("No shutdown pending.")
              next
            end
            delay = arg.nil? || arg == "now" ? 0 : Integer(arg, exception: false)
            ctx.usage! unless delay && delay >= 0
            Log.audit("SHUTDOWN requested by #{ctx.actor.name} (#{delay}s)")
            ctx.engine.request_shutdown("requested by #{ctx.actor.name}", delay: delay)
          end

          r.register("copyover", aliases: %w[hotboot], capability: "admin", category: "admin", abbrev: false,
                                 help: "Hot reboot: restart the server process with fresh code and content " \
                                       "without disconnecting players (TLS players must reconnect).") do |ctx|
            co = ctx.engine.copyover
            ctx.fail!("Copyover is only available when the server was started with bin/yamimud.") unless co&.available?
            jobs = ctx.engine.jobs
            ctx.fail!("A copyover is already being checked.") if jobs.names.include?("copyover preflight")
            # The checks (every pack, the configuration, pending world
            # expansions) are unchanged, but run as a sliced job: with large
            # content they take seconds, and players are served meanwhile.
            # The reboot happens only if every check passes.
            actor = ctx.actor
            engine = ctx.engine
            tell = ->(text) { actor.send_text(text) if actor.respond_to?(:send_text) }
            jobs.start("copyover preflight", work: -> { co.preflight! }, done: lambda do |_ok, err|
              next tell.("{red}Copyover aborted, a check failed: #{ANSI.escape(err.message)}{x}") if err

              Log.audit("COPYOVER by #{actor.name}")
              begin
                engine.perform_copyover(by: actor.name)
              rescue YamiMUD::Error => e
                tell.("{red}Copyover aborted: #{ANSI.escape(e.message)}{x}")
              end
            end)
            ctx.reply("Checking every content pack before the hot reboot...")
          end

          r.register("gmcp", **opts, abbrev: false, usage: "gmcp [<player> | server | watch <player>|new | stop]",
                             help: "What players' clients say over GMCP: who uses it, what a client supports, what the server lists, or the " \
                                   "messages as they pass ('watch new': every connection from now on). Passwords and written text are never shown.") do |ctx|
            Admin.gmcp(ctx)
          end

          r.register("metrics", **opts, usage: "metrics [json]",
                                help: "Engine health: loop latency, connections, queues, storage, memory.") do |ctx|
            snap = ctx.engine.metrics_snapshot
            next ctx.reply(ANSI.escape(JSON.pretty_generate(snap))) if ctx.arg(0) == "json"

            g = snap["gauges"]
            lat = snap["latency_ms"]
            fmt = lambda do |name|
              h = lat[name] or next "  #{name.ljust(22)} -"
              "  #{name.ljust(22)} p50 #{h['p50']}  p95 #{h['p95']}  p99 #{h['p99']}  max #{h['max']}  (n=#{h['count']})"
            end
            lines = ["{bwhite}Engine metrics{x} (uptime #{Views.duration(snap['uptime_s'])})"]
            lines << "  connections #{g['connections']} #{g['connections_by_listener']}  sessions #{g['sessions_by_state']}"
            lines << "  characters #{g['characters_online']}/#{g['characters_in_world']}  entities #{g['entities']}  " \
                     "tasks #{g['scheduled_tasks']}  queued input #{g['queued_input_lines']}"
            lines << "  writer queue #{g['writer_queue']}  hash queue #{g['hash_queue']}  journal #{g['journal_bytes']}B  " \
                     "degraded #{g['storage_degraded']}  rss #{g['memory_rss_kb']}KB"
            lines << "{bwhite}Latency (ms){x}"
            %w[loop.work_ms command_ms storage.commit_ms writer.queue_wait_ms auth.hash_ms backup_ms].each { |n| lines << fmt.(n) }
            lines << "{bwhite}Counters{x}"
            snap["counters"].sort.each_slice(3) { |sl| lines << "  #{sl.map { |k, v| "#{k}=#{v}" }.join('  ')}" }
            ctx.reply(lines.join("\n"))
          end

          r.register("storage", **opts, usage: "storage [release]",
                                help: "Storage and durability status. 'storage release' acknowledges held output " \
                                      "without durability until saving works again (choose availability).") do |ctx|
            if ctx.arg(0) == "release"
              Log.audit("STORAGE RELEASE by #{ctx.actor.name}")
              ctx.engine.force_release!
              next ctx.reply("{byellow}Held output released; acknowledgements are not durable until saving recovers.{x}")
            end
            st = ctx.engine.durability_status
            st["primary_error"] = ctx.engine.store.last_error&.message
            st["fallback_journal"] = ctx.engine.store.fallback_path
            ctx.reply(st.map { |k, v| "  #{k.ljust(18)} #{ANSI.escape(v.inspect)}" }.unshift("{bwhite}Storage{x}").join("\n"))
          end

          r.register("tls", **opts, usage: "tls [status|reload]",
                            help: "TLS front status, or reload the certificate from disk without a restart " \
                                  "(new handshakes use it; connected players are unaffected). SIGHUP also reloads.") do |ctx|
            engine = ctx.engine
            show = lambda do |title, h|
              lines = h.map { |k, v| "  #{k.to_s.ljust(22)} #{ANSI.escape(v.is_a?(Hash) ? JSON.generate(v) : v.inspect)}" }
              ctx.reply(["{bwhite}#{title}{x}", *lines].join("\n"))
            end
            case ctx.arg(0)
            when "reload"
              engine.reload_tls! { |r| show.("TLS reload#{r['ok'] ? '' : ' FAILED'}", r) }
            else
              health = engine.tls_front_health
              next ctx.reply("No TLS front is running (tls.front off or TLS disabled).") unless health

              engine.front_request("status") { |r| show.("TLS front", health.merge("live" => r)) }
            end
          end

          r.register("integrity", **opts, help: "Check world invariants (single ownership, unique ids).") do |ctx|
            problems = ctx.world.integrity_report
            ctx.reply(problems.empty? ? "{green}World integrity OK: #{ctx.world.entity_count} entities.{x}" :
                                        (["{red}#{problems.size} problem(s):{x}"] + problems.first(20).map { |p| "  #{p}" }).join("\n"))
          end

          r.register("saveall", **opts, help: "Save all players and the world.") do |ctx|
            ctx.reply("Saving...")
            ctx.engine.snapshot_everything(reason: "saveall by #{ctx.actor.name}") do |error|
              ctx.reply(error ? "{red}Save FAILED: #{ANSI.escape(error.message)}{x}" : "Saved.")
            end
          end

          r.register("backup", **opts, help: "Save everything and take a backup snapshot now.") do |ctx|
            ctx.reply("Saving and backing up...")
            engine = ctx.engine
            engine.snapshot_everything(reason: "backup by #{ctx.actor.name}") do |error|
              next ctx.reply("{red}Save FAILED; no backup taken.{x}") if error

              path = nil
              engine.writer.enqueue(label: "manual backup",
                                    callback: ->(e) { ctx.reply(e ? "{red}Backup failed: #{ANSI.escape(e.message)}{x}" : "Backup written: #{File.basename(path)}") }) do
                path = engine.backups.snapshot!("manual")
              end
            end
          end

          r.register("reload", capability: "owner", category: "admin", usage: "reload <pack> [check | conditions | triggers | timers | undo]",
                               help: "Hot-reload a content pack from disk, or only some of its definitions. 'check' shows what would change. " \
                                     "The old version stays if the new one fails.") do |ctx|
            ctx.require_args!
            reload(ctx)
          end
        end

        def reload(ctx)
          name, *parts = ctx.argv
          loader = ctx.engine.loader
          ctx.fail!("Pack #{name} is not loaded.") unless loader.loaded.key?(name)
          known = Content::Loader::RELOADABLE.keys
          parts = parts.map(&:downcase).uniq
          ctx.usage! unless parts.empty? || parts == %w[check] || parts == %w[undo] || (parts - known).empty?
          begin
            case parts.first
            when nil
              loader.reload(name)
              said = "Content pack #{name} reloaded."
            when "check" then return ctx.reply("{bwhite}#{name}: nothing is wrong with its files{x}\n#{reload_preview(loader.preview(name))}")
            when "undo" then said = "#{name}: the definitions from before are back. #{change_words(loader.undo_definitions(name))}"
            else said = "#{name}: #{parts.join(' and ')} reloaded, and nothing else. #{change_words(loader.reload_definitions(name, parts))} ('reload #{name} undo' puts the old ones back.)"
            end
            Log.audit("RELOAD #{ctx.argv.join(' ')} by #{ctx.actor.name}")
            ctx.reply(said)
          rescue StandardError, ScriptError => e
            raise if e.is_a?(CommandError)

            incident = Log.exception(e, "reloading #{name}")
            ctx.reply("{red}Reload failed; the previous version is still active (incident #{incident}).{x}\n#{ANSI.escape(e.message)}")
          end
        end

        def change_words(c)
          words = c.filter_map { |k, l| "#{l.size} #{k}#{" (#{l.first(6).join(', ')}#{', ...' if l.size > 6})" unless l.empty?}" unless l.empty? }
          words.empty? ? "Nothing is different." : "#{words.join('; ')}."
        end

        def reload_preview(r)
          out = ["  definitions  #{change_words(r['definitions'])}", "  commands     #{change_words(r['commands'])}"]
          out << "  hooks        #{r['hooks'].join(' now, ')} then" if r["hooks"].uniq.size > 1
          out << "  tasks        #{r['tasks'].join(' now, ')} then" if r["tasks"].uniq.size > 1
          (out << "Nothing has been changed. 'reload <pack>' takes it up.").join("\n")
        end

        # -- gmcp (1.0.29): docs/PROTOCOLS.md#watching-gmcp ---------------------------------------

        def gmcp(ctx)
          e = ctx.engine
          word, name = ctx.argv
          case word.to_s.downcase
          when ""
            rows = e.sessions.values.map do |s|
              pr = s.protocols
              on = pr&.gmcp?
              [s.id, s.character&.name || s.account&.name || "-", client_of(pr), on ? "yes" : "no", on ? pr.gmcp_supports.size : "-"]
            end
            w = e.gmcp_watch.watching(ctx.session)
            ctx.reply([Views.table(rows, %w[id who client gmcp declares], viewer: ctx.actor),
                       w ? "You are watching #{w.target == :new ? 'new connections' : 'a connection'} ('gmcp stop')." : nil,
                       "'gmcp <player>' for one; 'gmcp watch <player>' or 'gmcp watch new' for the messages."].compact.join("\n"))
          when "server"
            l = e.gmcp_packages.supported
            told = e.config["protocols.gmcp"] != false && e.config["protocols.gmcp_advertise_supports"] != false
            ctx.reply("The server supports #{l.size} packages#{told ? ', and tells clients so' : ' (clients are not told: protocols.gmcp_advertise_supports)'}:\n" +
                      Views.format_for(ctx.actor).wrap(l.join(", ")))
          when "watch"
            ctx.usage! unless name
            target = name.casecmp?("new") ? :new : gmcp_session(ctx, name)
            if target != :new && !e.gmcp_watch.allowed?(ctx.session, target)
              ctx.fail!("You may not watch them.")
            end
            Log.audit("GMCP WATCH #{ctx.actor.name} watches #{target == :new ? 'new connections' : name}")
            e.gmcp_watch.start(ctx.session, target)
            ctx.reply("Watching #{target == :new ? 'every connection from now on' : name.capitalize}: up to #{GmcpWatch::MINUTES} minutes or " \
                      "#{GmcpWatch::MAX_MESSAGES} messages. 'gmcp stop' ends it.")
          when "stop" then ctx.reply(e.gmcp_watch.stop(ctx.session) ? "You stop watching." : "You are watching nothing.")
          else ctx.reply(gmcp_client(ctx, gmcp_session(ctx, word), word))
          end
        end

        # A player's session, or a connection by its number (see `gmcp`).
        def gmcp_session(ctx, name)
          s = name.match?(/\A\d+\z/) ? ctx.engine.sessions[name.to_i] : ctx.world.character(name)&.session
          s or ctx.fail!("No such player or connection online.")
        end

        def client_of(protocols) = protocols ? ANSI.escape(protocols.info[:client]) : "-"

        def gmcp_client(ctx, session, name)
          pr = session.protocols or return "Nothing is known of that connection."
          who = session.character&.name || session.account&.name || "Connection #{name}"
          return "#{who}: #{client_of(pr)}, over #{pr.info[:transport]}. GMCP is not in use." unless pr.gmcp?

          l = pr.gmcp_supports.sort.map { |n, v| "#{n} #{v}" }
          strict = ctx.engine.config["protocols.gmcp_strict_supports"]
          ["#{who}: #{client_of(pr)}, over #{pr.info[:transport]}. GMCP is in use.",
           l.empty? ? "The client has not said what it supports#{', so it is sent everything' if strict}." : "The client says it supports:\n#{Views.format_for(ctx.actor).wrap(ANSI.escape(l.join(', ')))}",
           strict ? "Only those are sent (protocols.gmcp_strict_supports)." : "Everything is sent, whatever it says (protocols.gmcp_strict_supports is off)."].join("\n")
        end
      end
    end
  end
end
