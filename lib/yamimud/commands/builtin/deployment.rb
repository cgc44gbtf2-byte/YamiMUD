# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Live update and deployment administrative commands. Releases come from
      # this machine (import) or, where a repository is set, from GitHub.
      #
      #   update import                            what the approved directories hold
      #   update import <file|directory> [as <id>] [--sha256 HEX]   (background)
      #   update check [ref]                       (background)
      #   update status
      #   update versions [limit]
      #   update changes [ref]
      #   update fetch [ref] [--sha256 HEX] [--local FILE]   (background; FILE in deployment/engine/inbox)
      #   update validate [release_id] [--skip-tests] [--exception REASON...]   (background)
      #   update ops [id] | update cancel-op <id>
      #   update diff [release_id]
      #   update apply [release_id] [--approve-migration] [--approve-expansion] [--approve-content-pins] [--approve DIGEST]
      #   update hotboot [release_id] [--approve DIGEST]
      #   update schedule <seconds> [release_id] [--approve-migration] [--approve-expansion]
      #   update cancel
      #   update rollback [release_id] [--hotboot]
      #   update history [limit]
      #   update logs [deployment_id] [limit]
      #   update reset-attempts
      #   update config
      module DeploymentCommands
        module_function

        def register(r)
          r.register(
            "update",
            capability: "admin",
            category: "admin",
            abbrev: false,
            usage: "update <status|import|check|versions|changes|fetch|validate|ops|cancel-op|diff|apply|hotboot|schedule|cancel|rollback|" \
                   "history|logs|reset-attempts|config> [args]",
            help: "Manage updates: releases from this machine (import) or an optional GitHub repository, background staging and validation, digest-bound approval, supervised " \
                  "activation, copyover or transactional content reload, health verification and rollback (docs/DEPLOYMENT.md)."
          ) do |ctx|
            sub = ctx.arg(0)&.downcase
            ctx.usage! unless sub

            dep = ctx.engine.deployment
            by = ctx.actor&.name || ctx.account&.name || "admin"
            rest = ctx.argv.drop(1)

            begin
              case sub
              when "check" then cmd_check(ctx, dep, by, rest)
              when "ops", "operations", "progress" then cmd_ops(ctx, dep, rest)
              when "cancel-op" then cmd_cancel_op(ctx, dep, by, rest)
              when "reset-attempts" then cmd_reset_attempts(ctx, dep, by)
              when "status" then cmd_status(ctx, dep)
              when "versions" then cmd_versions(ctx, dep, rest)
              when "changes" then cmd_changes(ctx, dep, rest)
              when "import" then cmd_import(ctx, dep, by, rest)
              when "fetch" then cmd_fetch(ctx, dep, by, rest)
              when "validate" then cmd_validate(ctx, dep, by, rest)
              when "diff" then cmd_diff(ctx, dep, rest)
              when "apply" then cmd_apply(ctx, dep, by, rest, hotboot: false)
              when "hotboot" then cmd_apply(ctx, dep, by, rest, hotboot: true)
              when "schedule" then cmd_schedule(ctx, dep, by, rest)
              when "cancel" then cmd_cancel(ctx, dep, by)
              when "rollback" then cmd_rollback(ctx, dep, by, rest)
              when "history" then cmd_history(ctx, dep, rest)
              when "logs" then cmd_logs(ctx, dep, rest)
              when "config" then cmd_config(ctx, dep)
              else ctx.usage!
              end
            rescue YamiMUD::Error => e
              ctx.fail!(ANSI.escape(e.message))
            end
          end
        end

        def started(ctx, op, what)
          ctx.reply("#{what} started in the background (operation #{op['id']}); you'll be told when it ends. " \
                    "'update ops #{op['id']}' shows its progress.")
        end

        def cmd_check(ctx, dep, by, rest)
          started(ctx, dep.check_async(by: by, ref: rest[0]), "Update check")
        end

        def cmd_ops(ctx, dep, rest)
          if rest[0]
            op = dep.operation(rest[0]) or ctx.fail!("No operation #{rest[0]}.")
            lines = ["{bwhite}Operation #{op['id']} (#{op['kind']}): #{op['state']}{x}", "  by       #{op['by']}",
                     "  started  #{op['started_at'] || op['created_at']}"]
            lines << "  error    #{ANSI.escape(op['error'].to_s)}" if op["error"]
            Array(op["progress"]).last(12).each { |pr| lines << "  #{pr['at'].to_s[11, 8]} #{ANSI.escape(pr['message'].to_s)}" }
            ctx.reply(lines.join("\n"))
            show_validation(ctx, op["result"]) if op["kind"] == "validate" && op["result"].is_a?(Hash)
            return
          end
          list = dep.operations.list(limit: 10)
          return ctx.reply("No deployment operations.") if list.empty?

          rows = list.map { |o| [o["id"], o["kind"], o["state"], o["by"].to_s, (o["created_at"] || "").to_s[0, 19], Array(o["progress"]).last&.dig("message").to_s[0, 40]] }
          ctx.reply(Views.table(rows, %w[id kind state by created progress]))
        end

        def cmd_cancel_op(ctx, dep, by, rest)
          ctx.usage! unless rest[0]
          dep.cancel_operation(rest[0], by: by)
          ctx.reply("Cancelling #{rest[0]} (its processes are being stopped).")
        end

        def cmd_reset_attempts(ctx, dep, by)
          dep.reset_attempts!
          Log.audit("DEPLOYMENT attempts reset by #{by}")
          ctx.reply("Failed deployment attempts reset.")
        end

        def cmd_status(ctx, dep)
          st = dep.status
          lines = [
            "{bwhite}Deployment Status{x}",
            "  enabled     #{st['enabled']}",
            "  version     #{st['current_version']} (data schema #{st['current_schema'].inspect})",
            "  release     #{st['current_release'] || '(unmanaged root)'} (running #{st['running_release'] || 'unmanaged tree'})",
            "  activation  #{st['activation_mode']}#{st['sandboxed'] ? ' (Landlock sandbox active)' : ''}",
            "  sources     #{st['repository'] ? "GitHub #{st['repository']} [#{st['branch']} / #{st['channel']}] and " : ''}this machine (update import)",
            "  players     #{st['connected_players']} connected",
            "  copyover    #{st['copyover_available'] ? 'available' : 'unavailable (not started with bin/yamimud)'}",
            "  locked      #{st['locked']}",
            "  attempts    #{st['failed_attempts']} failed (limit #{st['max_attempts']})",
            "  releases    #{st['releases'].size} retained",
            "  backups     #{st['backups'].size} recent"
          ]
          if (staged = st["staged"])
            lines << "  staged      #{staged['release_id']} (#{staged.dig('classification', 'category')}, tree #{staged['digest'].to_s[0, 12]})"
          end
          if (val = st["validation"])
            lines << "  validation  #{val['ok'] ? '{green}PASSED{x}' : '{red}FAILED{x}'} (#{val['release_id']}, #{val['digest'].to_s[0, 12]})"
          end
          if (sch = st["scheduled"])
            lines << "  scheduled   #{sch['release_id']} in #{sch['remaining']}s (by #{sch['scheduled_by']})"
          end
          if (j = st["journal"])
            lines << "  in flight   #{j['id']} #{j['state']} -> #{j.dig('target', 'release_id')}"
          end
          if (h = st["health"])
            lines << "  health      #{h['state']} (#{Array(h['checks']).count { |c| c['ok'] }}/#{Array(h['checks']).size} checks)"
          end
          if (lkg = st["last_known_good"])
            lines << "  last good   #{lkg['release_id'] || '(unmanaged)'} (v#{lkg['version']}, verified #{lkg['verified_at']})"
          end
          Array(st["operations"]).select { |o| %w[queued running].include?(o["state"]) }.each do |o|
            lines << "  running     #{o['id']} #{o['kind']}: #{Array(o['progress']).last&.dig('message')}"
          end
          lines << "  previous    #{st['previous_release'] || '-'}"
          if (x = st["expansions"]) && x["error"]
            lines << "  expansions  can't be read: #{ANSI.escape(x['error'])}"
          elsif x
            pend = Array(x["pending_in_world"])
            lines << "  expansions  #{pend.empty? ? 'none pending in this world' : "pending in this world: #{ANSI.escape(pend.join(', '))} (needs maintenance)"}"
            if (sx = x["staged"]) && !Array(sx["pending"]).empty?
              lines << "              staged release brings #{ANSI.escape(sx['pending'].join(', '))}: adds #{ANSI.escape(Hash(sx['added']).sort.map { |k, v| "#{v} #{k}" }.join(', '))}" \
                       "#{Array(sx['conflicts']).empty? ? '' : "; #{sx['conflicts'].size} conflict(s)"} (update apply --approve-expansion)"
            end
          end
          if (m = st["migration"])
            lines << "  migration   #{m['id']} #{m['state']} -> #{m['release_id']} (schema #{m['from_schema']} -> #{m['to_schema']}#{Array(m['expansions']).empty? ? '' : "; expansions #{ANSI.escape(m['expansions'].join(', '))}"})"
          end
          if (ct = st["content_transaction"])
            lines << "  content tx  #{ct['id']} #{ct['state']} (#{ct['mode']}: #{Array(ct['packs']).join(', ')})#{ct['held'] ? ' HELD' : ''}"
          end
          if (bv = st["backup_verification"])
            lines << "  backup      #{bv['name']} #{bv['verified'] ? 'verified' : 'NOT verified'} (#{bv['files']} files, fsck errors #{bv['fsck_errors'].inspect})"
          end
          if (sn = st["snapshot"])
            lines << "  snapshot    #{sn['ok'] ? 'consistent' : 'INCONSISTENT'} (#{sn['files']} files, #{sn['source']})"
          end
          iso = st["isolation"] || {}
          lines << "  isolation   #{iso['level']} (policy #{iso['policy']})#{Array(iso['limitations']).empty? ? '' : ": #{Array(iso['limitations']).first}"}"
          if (hb = st["heartbeat"])
            lines << "  heartbeat   pid #{hb['pid']} boot #{hb['boot_id']} #{hb['release_id'] || '-'} age #{hb['age']}s lag #{hb['lag'].inspect}s"
          end
          if (w = st["watchdog"])
            lines << "  watchdog    #{w['phase'] || '-'} child #{w['child'] || '-'}#{w['last_kill'] ? "; last kill: #{w.dig('last_kill', 'why')}" : ''}"
          end
          lines << "  {bred}INTERVENTION REQUIRED{x}: #{ANSI.escape(st.dig('intervention', 'reason').to_s)}" if st["intervention"]
          Array(st["pending_recovery"]).each { |r| lines << "  recovery    #{ANSI.escape(r)}" }
          Array(st.dig("consistency", "notes")).each { |n| lines << "  {yellow}mismatch{x}    #{ANSI.escape(n)}" }
          ctx.reply(lines.join("\n"))
        end

        def cmd_versions(ctx, dep, rest)
          limit = Integer(rest[0], exception: false) || 15
          started(ctx, dep.versions_async(limit: limit, by: ctx.actor&.name || "admin"), "Listing releases")
        end

        def cmd_changes(ctx, dep, rest)
          started(ctx, dep.changes_async(ref: rest[0], by: ctx.actor&.name || "admin"), "Fetching release notes")
        end

        def cmd_fetch(ctx, dep, by, rest)
          opt = ->(name) { (i = rest.index(name)) ? rest[i + 1] : nil }
          ref = rest.reject.with_index { |a, i| a.start_with?("--") || %w[--sha256 --local].include?(rest[i - 1]) && i.positive? }.first
          op = dep.fetch_async(ref: ref, by: by, expected_sha256: opt.("--sha256"), local_source: opt.("--local"))
          started(ctx, op, "Fetch")
        end

        # A release from this machine.
        def cmd_import(ctx, dep, by, rest)
          sha = (i = rest.index("--sha256")) ? rest[i + 1] : nil
          words = i ? rest[0...i] + rest.drop(i + 2) : rest.dup
          id = words.size >= 3 && words[-2].casecmp?("as") ? words.pop(2).last : nil
          if words.empty?
            list = dep.local_releases
            where = dep.local_source_dirs.map { |d| "  #{ANSI.escape(d)}" }.join("\n")
            return ctx.reply("Nothing to import. Put a release (a folder, .zip, .tar.gz or .tar) in:\n#{where}") if list.empty?

            rows = list.map { |r| [r["name"], r["kind"], r["bytes"] ? "#{(r['bytes'] / 1024.0).ceil} KB" : "", File.dirname(r["path"])] }
            return ctx.reply("#{Views.table(rows, %w[name kind size in])}\n'update import <name>' stages one.")
          end
          started(ctx, dep.import_async(words.join(" "), by: by, as: id, expected_sha256: sha), "Import")
        end

        def cmd_validate(ctx, dep, by, rest)
          ex = (i = rest.index("--exception")) ? rest.drop(i + 1).join(" ") : nil
          args = (i ? rest.take(i) : rest)
          skip_tests = args.include?("--skip-tests")
          rel = args.find { |a| !a.start_with?("--") }
          op = dep.validate_async(release_id: rel, by: by, run_tests: skip_tests ? false : nil, skip_reason: ex)
          started(ctx, op, "Validation#{ex ? ' (test exception recorded)' : ''}")
        end

        def show_validation(ctx, res)
          lines = ["{bwhite}Validation (#{res['release_id']}): #{res['ok'] ? '{green}PASSED{x}' : '{red}FAILED{x}'}{x} tree #{res['digest'].to_s[0, 12]}"]
          Array(res["checks"]).each do |chk|
            mark = chk["ok"] ? "{green}OK{x}" : "{red}FAIL{x}"
            lines << "  [#{mark}] #{chk['name'].ljust(22)} #{ANSI.escape(chk['detail'].to_s)}"
          end
          ctx.reply(lines.join("\n"))
        end

        def cmd_diff(ctx, dep, rest)
          d = dep.diff(release_id: rest[0])
          cls = d["classification"] || {}
          lines = [
            "{bwhite}Diff for #{ANSI.escape(d['release_id'].to_s)} (#{cls['category']}){x}",
            "  systems   #{Array(cls['affected_systems']).join(', ')}",
            "  added     #{d['added'].size}  modified #{d['modified'].size}  removed #{d['removed'].size}"
          ]
          (d["added"].map { |f| "+ #{f}" } + d["modified"].map { |f| "~ #{f}" } + d["removed"].map { |f| "- #{f}" }).first(30).each do |line|
            lines << "  #{ANSI.escape(line)}"
          end
          ctx.reply(lines.join("\n"))
        end

        def cmd_apply(ctx, dep, by, rest, hotboot:)
          approve = rest.include?("--approve-migration")
          expand = rest.include?("--approve-expansion")
          pins = rest.include?("--approve-content-pins")
          digest = (i = rest.index("--approve")) ? rest[i + 1] : nil
          rel = rest.reject.with_index { |a, i| a.start_with?("--") || (i.positive? && rest[i - 1] == "--approve") }.first
          res = dep.apply(by: by, release_id: rel, hotboot: hotboot, approve_migration: approve, approve_content_pins: pins,
                          approval: digest, approve_expansion: expand)
          if res["mode"] == "maintenance"
            return ctx.reply("Deployment #{res['deployment']}: maintenance deployment of #{ANSI.escape(res['release_id'].to_s)} accepted; maintenance announced. " \
                             "The server stops, the supervisor backs up (verified), migrates and applies world expansions as needed, " \
                             "validates and starts it (state: #{res['migration']}).")
          end
          ctx.reply("Deployment #{res['deployment']}: release #{ANSI.escape(res['release_id'].to_s)} is being prepared in the background " \
                    "(#{res['operation'] ? "operation #{res['operation']}: " : ''}tree re-checked, verified backup, content). " \
                    "It is then activated #{res['live'] ? '(live content reload)' : '(copyover or restart)'} and verified for " \
                    "#{dep.health.window_seconds}s before it counts as healthy; you'll be told how it ends.")
        end

        def cmd_schedule(ctx, dep, by, rest)
          ctx.usage! if rest.empty?
          delay = Integer(rest[0], exception: false)
          ctx.usage! unless delay && delay >= 0
          approve = rest.include?("--approve-migration")
          expand = rest.include?("--approve-expansion")
          i = rest.index("--approve")
          approval = i && rest[i + 1]
          rel = rest.drop(1).reject { |a| a == approval }.find { |a| !a.start_with?("--") }
          sch = dep.schedule(delay_seconds: delay, by: by, release_id: rel, approve_migration: approve, approval: approval,
                             approve_expansion: expand)
          ctx.reply("Scheduled deployment of #{ANSI.escape(sch['release_id'])} in #{delay}s (at #{sch['execute_at']}).")
        end

        def cmd_cancel(ctx, dep, by)
          if dep.cancel(by: by)
            ctx.reply("Scheduled deployment cancelled.")
          else
            ctx.fail!("No deployment is currently scheduled.")
          end
        end

        def cmd_rollback(ctx, dep, by, rest)
          hotboot = rest.include?("--hotboot")
          rel = rest.find { |a| !a.start_with?("--") }
          res = dep.rollback(target_release_id: rel, by: by, hotboot: hotboot, confirm_data_loss: rest.include?("--confirm-data-loss"))
          ctx.reply("Rolled back from #{res['from'] || '(none)'} to #{ANSI.escape(res['to'])}." \
                    "#{hotboot ? '' : " The game still runs #{res['from'] || 'the other one'} until its next restart or 'copyover' ('update rollback --hotboot' does both at once)."}")
        end

        def cmd_history(ctx, dep, rest)
          limit = Integer(rest[0], exception: false) || 15
          entries = dep.history(limit: limit)
          return ctx.reply("No deployment history recorded.") if entries.empty?

          rows = entries.map do |e|
            [e["id"], e.dig("target", "release_id") || "-", e["category"] || "-", e["state"], e["by"] || "-",
             (e["started_at"] || "-").to_s[0, 19]]
          end
          ctx.reply(Views.table(rows, %w[id release category state by started]))
        end

        def cmd_logs(ctx, dep, rest)
          id = rest[0] && !rest[0].match?(/\A\d+\z/) ? rest[0] : nil
          limit = Integer(id ? rest[1] : rest[0], exception: false) || 40
          lines = dep.logs(deployment_id: id, limit: limit)
          return ctx.reply("No deployment logs found.") if lines.empty?

          ctx.reply(lines.map { |l| ANSI.escape(l) }.join("\n"))
        end

        def cmd_config(ctx, dep)
          cfg = dep.config_view
          lines = ["{bwhite}Deployment Configuration (secrets redacted){x}"]
          cfg.sort.each do |k, v|
            lines << "  #{k.ljust(24)} #{ANSI.escape(v.is_a?(Hash) ? JSON.generate(v) : v.inspect)}"
          end
          ctx.reply(lines.join("\n"))
        end
      end
    end
  end
end
