# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # GitHub-integrated live update and deployment administrative commands.
      #
      #   update check [ref]
      #   update status
      #   update versions [limit]
      #   update changes [ref]
      #   update fetch [ref]
      #   update validate [release_id] [--skip-tests]
      #   update diff [release_id]
      #   update apply [release_id] [--approve-migration]
      #   update hotboot [release_id] [--approve-migration]
      #   update schedule <seconds> [release_id] [--approve-migration]
      #   update cancel
      #   update rollback [release_id] [--hotboot] [--confirm-data-loss]
      #   update history [limit]
      #   update logs [deployment_id] [limit]
      #   update config
      module DeploymentCommands
        module_function

        def register(r)
          r.register(
            "update",
            capability: "admin",
            category: "admin",
            abbrev: false,
            usage: "update <check|status|versions|changes|fetch|validate|diff|apply|hotboot|schedule|cancel|rollback|history|logs|config> [args]",
            help: "Manage GitHub-integrated live updates, staged validation, copyover deployments, and rollbacks."
          ) do |ctx|
            sub = ctx.arg(0)&.downcase
            ctx.usage! unless sub

            dep = ctx.engine.deployment
            by = ctx.actor&.name || ctx.account&.name || "admin"
            rest = ctx.argv.drop(1)

            begin
              case sub
              when "check" then cmd_check(ctx, dep, by, rest)
              when "status" then cmd_status(ctx, dep)
              when "versions" then cmd_versions(ctx, dep, rest)
              when "changes" then cmd_changes(ctx, dep, rest)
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

        def cmd_check(ctx, dep, by, rest)
          res = dep.check(by: by, ref: rest[0])
          lines = [
            "{bwhite}Update Check{x}",
            "  running     YamiMUD #{res['current_version']} (#{res['current_commit'] || 'unpinned'})",
            "  available   #{ANSI.escape(res['name'].to_s)} (#{res['commit'].to_s[0, 12]})",
            "  status      #{res['update_available'] ? '{byellow}Update available{x}' : '{green}Up to date{x}'}"
          ]
          ctx.reply(lines.join("\n"))
        end

        def cmd_status(ctx, dep)
          st = dep.status
          lines = [
            "{bwhite}Deployment Status{x}",
            "  enabled     #{st['enabled']}",
            "  version     #{st['current_version']} (schema #{st['current_schema']})",
            "  release     #{st['current_release'] || '(unmanaged root)'}",
            "  repository  #{st['repository'] || '(unset)'} [#{st['branch']} / #{st['channel']}]",
            "  players     #{st['connected_players']} connected",
            "  copyover    #{st['copyover_available'] ? 'available' : 'unavailable (not started with bin/yamimud)'}",
            "  locked      #{st['locked']}",
            "  releases    #{st['releases'].size} retained",
            "  backups     #{st['backups'].size} recent"
          ]
          if (staged = st["staged"])
            lines << "  staged      #{staged['release_id']} (#{staged.dig('classification', 'category')})"
          end
          if (val = st["validation"])
            lines << "  validation  #{val['ok'] ? '{green}PASSED{x}' : '{red}FAILED{x}'} (#{val['release_id']})"
          end
          if (sch = st["scheduled"])
            lines << "  scheduled   #{sch['release_id']} in #{sch['remaining']}s (by #{sch['scheduled_by']})"
          end
          if (lkg = st["last_known_good"])
            lines << "  last good   #{lkg['release_id']} (v#{lkg['version']})"
          end
          ctx.reply(lines.join("\n"))
        end

        def cmd_versions(ctx, dep, rest)
          limit = Integer(rest[0], exception: false) || 15
          list = dep.versions(limit: limit)
          return ctx.reply("No releases or tags found.") if list.empty?

          rows = list.map do |r|
            [r["tag"] || r["name"], (r["commit"] || "-").to_s[0, 12], r["prerelease"] ? "pre" : "stable",
             (r["published_at"] || "-").to_s[0, 10]]
          end
          ctx.reply(Views.table(rows, %w[release commit channel date]))
        end

        def cmd_changes(ctx, dep, rest)
          c = dep.changes(ref: rest[0])
          lines = [
            "{bwhite}Release Changes: #{ANSI.escape(c['name'].to_s)}{x}",
            "  commit  #{c['commit'].to_s[0, 12]}",
            "  date    #{c['published_at'] || '-'}"
          ]
          notes = c["notes"].to_s.strip
          lines << "  notes   #{ANSI.escape(notes[0, 800])}" unless notes.empty?
          Array(c["commits"]).first(15).each do |cm|
            lines << "  * #{cm['sha']} #{ANSI.escape(cm['message'].to_s)}"
          end
          ctx.reply(lines.join("\n"))
        end

        def cmd_fetch(ctx, dep, by, rest)
          meta = dep.fetch(ref: rest[0], by: by)
          cat = meta.dig("classification", "category")
          ctx.reply("Staged release #{ANSI.escape(meta['release_id'])} (version #{meta['version'] || 'unknown'}, category: #{cat}, #{meta['files_extracted']} files).")
        end

        def cmd_validate(ctx, dep, by, rest)
          skip_tests = rest.include?("--skip-tests")
          rel = rest.find { |a| !a.start_with?("--") }
          res = dep.validate(release_id: rel, by: by, run_tests: skip_tests ? false : nil)
          lines = ["{bwhite}Validation (#{res['release_id']}): #{res['ok'] ? '{green}PASSED{x}' : '{red}FAILED{x}'}{x}"]
          res["checks"].each do |chk|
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
          rel = rest.find { |a| !a.start_with?("--") }
          res = dep.apply(by: by, release_id: rel, hotboot: hotboot, approve_migration: approve)
          ctx.reply("Deployment applied: release #{ANSI.escape(res['release_id'].to_s)} (mode: #{res['mode']}, backup: #{res['backup'] || 'none'}).")
        end

        def cmd_schedule(ctx, dep, by, rest)
          ctx.usage! if rest.empty?
          delay = Integer(rest[0], exception: false)
          ctx.usage! unless delay && delay >= 0
          approve = rest.include?("--approve-migration")
          rel = rest.drop(1).find { |a| !a.start_with?("--") }
          sch = dep.schedule(delay_seconds: delay, by: by, release_id: rel, approve_migration: approve)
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
          confirm = rest.include?("--confirm-data-loss")
          rel = rest.find { |a| !a.start_with?("--") }
          res = dep.rollback(target_release_id: rel, by: by, hotboot: hotboot, confirm_data_loss: confirm)
          ctx.reply("Rolled back from #{res['from'] || '(none)'} to #{ANSI.escape(res['to'])}.")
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
