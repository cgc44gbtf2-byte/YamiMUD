# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The deployment service behind the in-game `update` commands and the
    # Studio's /api/deployment/* endpoints (same locking, validation,
    # backup, audit and safety rules for both).
    #
    # A deployment, from the server's side:
    #
    #   fetch, validate     background worker processes (Operations): the
    #                       game loop never waits on GitHub, archives,
    #                       hashing or tests
    #   apply               on the loop, at a controlled boundary: checks the
    #                       staged tree is still exactly what was validated
    #                       and approved (its digest), takes the deployment
    #                       lock (kept across the copyover), records
    #                       everything needed to undo it in the journal,
    #                       backs up (verified), saves, then asks for
    #                       activation
    #   activation         carried out by the supervisor (or in-process when
    #                       there is none and no sandbox): promote, move the
    #                       link, all recorded so an interruption is undone
    #   copyover / reload   into the new release (engine updates), or a
    #                       transactional multi-pack reload (content updates)
    #   verification       the new server checks itself for the whole health
    #                       window (Health); only then "healthy" and last
    #                       known good. A failure rolls back when the policy
    #                       allows and the data is compatible; otherwise it
    #                       stops for an administrator.
    #
    # States: activating, activated, copyover, verifying, healthy, failed,
    # rolled_back (and maintenance for migrations, which never hot-boot: the
    # supervisor stops the server, migrates with the candidate, checks the
    # data and only then lets players back in).
    class System
      IN_FLIGHT = Journal::IN_FLIGHT_STATES
      REQUEST_TIMEOUT = 30

      attr_reader :engine, :config, :layout, :journal, :notifications, :validator, :client, :activator, :operations, :health
      attr_accessor :test_runner

      def initialize(engine, client: nil, test_runner: nil)
        @engine = engine
        @config = engine.config
        @layout = Layout.new(@config)
        @journal = Journal.new(@layout)
        @notifications = Notifications.new(engine)
        @validator = Validator.new(@config, @layout)
        @activator = Activator.new(@config, @layout)
        @client = client || GitHubClient.new(@config, layout: @layout)
        @test_runner = test_runner
        @operations = Operations.new(self)
        @health = Health.new(engine, self)
        @last_check = nil
        @scheduled = nil
        @schedule_task = nil
        @check_task = nil
        @held_lock = nil
        @waits = {}
      end

      def enabled? = @config["deployment.enabled"] == true

      def require_enabled!
        raise ValidationError, "Deployment system is disabled (set deployment.enabled: true in config)." unless enabled?
      end

      def pipeline(progress: nil)
        Pipeline.new(@config, layout: @layout, client: @client, progress: progress, test_runner: @test_runner)
      end

      # -- who activates ----------------------------------------------------

      # "supervisor" when a deployment supervisor is watching this server,
      # "in_process" when the server may do it itself (no sandbox), or nil
      # (sandboxed without a supervisor: activation is impossible, and
      # refused before anything changes).
      def activation_mode
        return "supervisor" if supervised?
        return nil if Security::Landlock.active?

        "in_process"
      end

      def supervised?
        pid = ENV["YAMIMUD_SUPERVISOR_PID"].to_i
        return false unless pid.positive?

        doc = JSON.parse(File.read(@layout.supervisor_presence_path))
        doc["pid"] == pid && Time.now.utc - Time.parse(doc["heartbeat_at"].to_s) < 10
      rescue StandardError
        false
      end

      # -- boot ---------------------------------------------------------------

      # Called at the end of Engine#boot!.
      def on_boot!
        return unless enabled?

        @layout.ensure_engine_directories!
        adopt_lock_from_copyover
        if activation_mode == "in_process"
          @activator.recover!
          @activator.register_baseline! if @layout.current_release_id.nil? && @config["deployment.register_baseline"] != false
        end
        @health.start_heartbeat!
        verify_startup_health!
        start_background_checks!
      end

      def start_background_checks!
        return unless enabled? && @config["deployment.auto_check"]
        return if @check_task && !@check_task.cancelled?

        interval = (@config["deployment.check_interval"] || 3600).to_i.clamp(60, 86_400)
        @check_task = @engine.scheduler.every(interval, name: "deployment update check") do
          next if @operations.busy?

          check_async(by: "scheduler") do |op|
            res = op["result"]
            next unless op["state"] == "done" && res && res["update_available"]

            @notifications.announce("available", version: res["version"] || res["name"])
            attempt_automatic_deploy!(res) if @config["deployment.automatic_deploy"]
          end
        rescue StandardError => e
          Log.warn("scheduled update check failed: #{ConfigHelpers.redact_text(e.message)}")
        end
      end

      def stop!
        @schedule_task&.cancel!
        @check_task&.cancel!
        @schedule_task = @check_task = nil
        @operations.stop!
        @health.stop!
      end

      # -- discovery (blocking forms for tools and tests; the commands and
      # the Studio use the background forms) ------------------------------

      def check(by: "system", ref: nil)
        require_enabled!
        result = pipeline.check(ref: ref, current_commit: current_commit_sha)
        record_check(result, by)
      end

      def check_async(by: "system", ref: nil, &done)
        require_enabled!
        @operations.start("check", { "ref" => ref, "current_commit" => current_commit_sha }, by: by, &done)
      end

      def versions_async(limit: 20, by: "system", &done)
        require_enabled!
        @operations.start("versions", { "limit" => limit }, by: by, &done)
      end

      def changes_async(ref: nil, by: "system", &done)
        require_enabled!
        @operations.start("changes", { "ref" => ref || @last_check&.dig("commit"), "current_commit" => current_commit_sha }, by: by, &done)
      end

      def versions(limit: 20)
        require_enabled!
        rel = @client.list_releases(limit: limit)
        rel.empty? ? @client.list_tags(limit: limit) : rel
      end

      def changes(ref: nil)
        require_enabled!
        info = if ref && !ref.to_s.empty? then @client.resolve_ref(ref)
               elsif @last_check then @last_check
               else check(by: "changes")
               end
        out = info.slice("name", "version", "commit", "published_at").merge("notes" => info["notes"].to_s)
        cur = current_commit_sha
        if cur && info["commit"] && cur != info["commit"]
          begin
            out.merge!(@client.compare(cur, info["commit"]).slice("commits", "files", "ahead_by"))
          rescue Error => e
            out["compare_error"] = ConfigHelpers.redact_text(e.message)
          end
        end
        out
      end

      def fetch(ref: nil, by: "system", expected_sha256: nil, local_source: nil)
        require_enabled!
        @layout.with_lock(what: "fetch by #{by}") do
          meta = pipeline.fetch(ref: ref, by: by, expected_sha256: expected_sha256, local_source: local_source, tls: tls_facts)
          staged_recorded(meta, by)
          meta.except("manifest")
        end
      end

      def fetch_async(ref: nil, by: "system", expected_sha256: nil, local_source: nil, &done)
        require_enabled!
        refuse_while_in_flight!
        local_source = inbox_path!(local_source) if local_source
        @operations.start("fetch", { "ref" => ref, "expected_sha256" => expected_sha256, "local_source" => local_source,
                                     "tls" => tls_facts }, by: by, &done)
      end

      def validate(release_id: nil, by: "system", run_tests: nil, skip_reason: nil)
        require_enabled!
        @layout.with_lock(what: "validate by #{by}") do
          res = pipeline.validate(release_id: release_id, by: by, run_tests: run_tests, skip_reason: skip_reason)
          validated_recorded(res, by)
          res
        end
      end

      def validate_async(release_id: nil, by: "system", run_tests: nil, skip_reason: nil, &done)
        require_enabled!
        id = pipeline.staged_meta!(release_id)["release_id"]
        @operations.start("validate", { "release_id" => id, "run_tests" => run_tests, "skip_reason" => skip_reason }, by: by, &done)
      end

      # Called on the loop when a background operation ends.
      def operation_finished(op)
        res = op["result"]
        if op["state"] == "done"
          case op["kind"]
          when "check" then record_check(res, op["by"])
          when "fetch" then staged_recorded(res, op["by"])
          when "validate" then validated_recorded(res, op["by"])
          end
        else
          @journal.append_log(op["id"], "#{op['kind']} failed: #{op['error']}")
        end
        tell(op["by"], op_summary(op))
      end

      def diff(release_id: nil)
        require_enabled!
        meta = pipeline.staged_meta!(release_id)
        { "release_id" => meta["release_id"], "classification" => meta["classification"],
          "digest" => meta["digest"], "added" => meta.dig("diff", "added") || [],
          "modified" => meta.dig("diff", "modified") || [], "removed" => meta.dig("diff", "removed") || [] }
      end

      # -- apply ----------------------------------------------------------------

      # Activates a staged, validated release. approval: the digest the
      # administrator approved (when given, it must be this exact tree).
      def apply(by: "system", release_id: nil, hotboot: false, approve_migration: false, skip_exec: false,
                approve_content_pins: false, approval: nil)
        require_enabled!
        check_attempt_limit!
        refuse_while_in_flight!
        @last_apply = nil
        meta = pipeline.staged_meta!(release_id)
        id = meta["release_id"]
        val = pipeline.validation_for(id)
        raise ValidationError, "release #{id} has not been validated (update validate #{id})" unless val
        raise ValidationError, "release #{id} failed validation: #{Array(val['errors']).join('; ')}" unless val["ok"]

        digest = val["digest"]
        if approval && approval != digest
          raise ValidationError, "the approval was given for #{approval.to_s[0, 12]}, but #{id} is #{digest.to_s[0, 12]}: review it again"
        end
        unless meta["digest"] == digest && Manifest.digest(@layout.staged_path(id)) == digest
          raise ValidationError, "staged release #{id} changed after it was validated; fetch and validate it again"
        end

        cls = meta["classification"] || {}
        mode = activation_mode
        raise Error, "this server runs in the Landlock sandbox without a deployment supervisor: start it with bin/yamimud-supervisor" unless mode

        if cls["category"] == "migration"
          raise ValidationError, "Migration update (#{Array(cls['reasons']).join(', ')}) requires explicit approval (--approve-migration)." unless approve_migration
          raise ValidationError, "a migration release can't be hot-booted: it runs only through maintenance (update apply --approve-migration)" if hotboot
          return start_maintenance!(meta, val, by: by, mode: mode)
        end
        raise Error, "cannot deploy while a Studio draft publish is in progress; retry shortly" if studio_publish_busy?

        if by.to_s.start_with?("auto", "scheduled:auto") && !in_maintenance_window?
          raise Error, "automatic deployment refused outside the maintenance window (#{@config['deployment.maintenance_window']})"
        end
        live = !hotboot && cls["live_reload_eligible"] && @config["deployment.live_reload_content"] != false
        content = Content::Transaction.new(@engine, new_root: @layout.staged_path(id), changes: cls["pack_changes"],
                                                    old_root: @layout.current_release_path, approve_pins: approve_content_pins)
        problems = content.conflicts
        raise ValidationError, "deployment refused: #{problems.join('; ')}" unless problems.empty?

        lock = @layout.acquire_lock(what: "apply #{id} by #{by}")
        begin
          dep = begin_deployment!(meta, val, by: by, mode: mode, category: cls["category"], live: live)
          backup = create_deployment_backup!(dep)
          @notifications.announce("reconnect_required") if cls["tls_reconnect_required"] && !live
          @notifications.announce("saving")
          @journal.transition!("saving", detail: "Saving all world and character state", extra: { "backup" => backup })
          @engine.save_all!
        rescue StandardError => e
          @layout.release_lock(lock)
          fail_deployment!(e.message)
          raise
        end
        @held_lock = lock
        @notifications.announce("applying")
        @journal.transition!("activating", detail: "Requesting activation of #{id} (#{mode})")
        request_activation("activate", release_id: id, digest: digest, deployment: dep) do |res|
          activation_done(res, meta, content: content, live: live, skip_exec: skip_exec, by: by)
        end
        raise Error, "deployment of #{id} failed: #{@last_apply['error']}" if @last_apply && !@last_apply["ok"]

        @last_apply || { "ok" => true, "mode" => "activating", "release_id" => id, "deployment" => dep, "backup" => backup }
      end

      def hotboot(by: "system", release_id: nil, approve_migration: false, approval: nil, approve_content_pins: false)
        apply(by: by, release_id: release_id, hotboot: true, approve_migration: approve_migration, approval: approval,
              approve_content_pins: approve_content_pins)
      end

      def schedule(delay_seconds:, by: "system", release_id: nil, hotboot: true, approve_migration: false, approval: nil)
        require_enabled!
        delay = Integer(delay_seconds, exception: false)
        raise ValidationError, "schedule delay must be a non-negative integer (seconds)" unless delay && delay >= 0

        cancel(by: by, silent: true) if @scheduled
        meta = pipeline.staged_meta!(release_id)
        val = pipeline.validation_for(meta["release_id"])
        raise ValidationError, "validate #{meta['release_id']} before scheduling it" unless val && val["ok"]
        if approval && !approval.to_s.empty? && approval.to_s != val["digest"]
          raise ValidationError, "the approval was given for #{approval.to_s[0, 12]}, but #{meta['release_id']} is #{val['digest'].to_s[0, 12]}: review it again"
        end

        @scheduled = { "release_id" => meta["release_id"], "digest" => val["digest"], "scheduled_by" => by,
                       "scheduled_at" => Time.now.utc.iso8601, "execute_at" => (Time.now + delay).utc.iso8601,
                       "remaining" => delay, "hotboot" => hotboot, "approve_migration" => approve_migration }
        @notifications.announce("scheduled", remaining: @notifications.human_duration(delay))
        Log.audit("DEPLOYMENT SCHEDULE #{meta['release_id']} (#{val['digest'][0, 12]}) in #{delay}s by #{by}")
        remaining = delay
        @schedule_task = @engine.scheduler.every(1, name: "deployment countdown") do
          remaining -= 1
          @scheduled["remaining"] = remaining if @scheduled
          @notifications.announce("countdown", remaining: @notifications.human_duration(remaining)) if Notifications::COUNTDOWN_MARKS.include?(remaining)
          next unless remaining <= 0

          task = @schedule_task
          spec = @scheduled
          @schedule_task = @scheduled = nil
          task&.cancel!
          begin
            apply(by: "scheduled:#{spec['scheduled_by']}", release_id: spec["release_id"], hotboot: spec["hotboot"],
                  approve_migration: spec["approve_migration"], approval: spec["digest"])
          rescue StandardError => e
            Log.exception(e, "scheduled deployment")
            @engine.alert_staff("{bred}Scheduled deployment failed: #{ANSI.escape(e.message)}{x}")
          end
        end
        @scheduled
      end

      def cancel(by: "system", silent: false)
        return false unless @scheduled || (@schedule_task && !@schedule_task.cancelled?)

        @schedule_task&.cancel!
        @schedule_task = nil
        cancelled_id = @scheduled&.dig("release_id")
        @scheduled = nil
        unless silent
          @notifications.announce("cancelled")
          Log.audit("DEPLOYMENT CANCEL #{cancelled_id} by #{by}")
          @journal.append_log(cancelled_id || "schedule", "Scheduled deployment cancelled by #{by}")
        end
        true
      end

      # -- rollback ---------------------------------------------------------------

      # An administrator's rollback. Only to a release that runs on the data
      # as it is now (same schema): never a downgrade of the data, never a
      # restore of an older snapshot (that is done offline, deliberately).
      def rollback(target_release_id: nil, by: "system", hotboot: false, confirm_data_loss: false, skip_exec: false)
        require_enabled!
        refuse_while_in_flight!
        mode = activation_mode
        raise Error, "this server runs in the Landlock sandbox without a deployment supervisor: start it with bin/yamimud-supervisor" unless mode

        cur = @layout.current_release_id
        target = target_release_id || (@activator.last_known_good&.dig("release_id").then { |t| t == cur ? nil : t }) ||
                 (@layout.list_releases - [cur]).first
        raise ValidationError, "no previous release available to roll back to" unless target

        ok, why = @activator.compatible?(target)
        unless ok
          note = confirm_data_loss ? " (--confirm-data-loss no longer downgrades data automatically)" : ""
          raise ValidationError, "Rollback to #{target} is incompatible: #{why}. Never automatically downgrading data#{note}: " \
                                 "stop the server and restore a matching backup offline (bin/yamimud --restore NAME), then start #{target}."
        end
        lock = @layout.acquire_lock(what: "rollback by #{by}")
        dep = "rb-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
        @journal.start_transaction!(id: dep, target: { "release_id" => target, "schema" => Activator.release_facts(@layout.release_path(target))["schema"] },
                                    previous_release: cur, by: by, category: "rollback", extra: { "mode" => mode })
        @engine.save_all!
        @held_lock = lock
        request_activation("rollback", release_id: target, deployment: dep, reason: "rollback by #{by}") do |res|
          if res["ok"]
            @notifications.announce("rollback", release: target)
            Log.audit("DEPLOYMENT ROLLBACK #{cur} -> #{target} by #{by}")
            @engine.events.publish(:deployment_rolled_back, from: cur, to: target, by: by)
            if hotboot && !skip_exec && @engine.copyover&.available?
              @journal.transition!("copyover", detail: "Copyover into #{target} (rollback)")
              copyover_into(target, dep)
            else
              @journal.finalize!(outcome: "rolled_back", detail: "Rolled back from #{cur || 'unknown'} to #{target}#{hotboot ? '' : ' (takes effect at the next restart or copyover)'}")
              release_held_lock
            end
          else
            @journal.finalize!(outcome: "failed", detail: "rollback refused: #{res['error']}")
            release_held_lock
          end
        end
        { "ok" => true, "from" => cur, "to" => target, "path" => @layout.release_path(target), "deployment" => dep }
      end

      # -- after a copyover or a restart ----------------------------------------

      # Picks up a deployment in flight: verifies a new release, or recovers
      # from an interruption.
      def verify_startup_health!
        j = @journal.current
        return nil unless j && IN_FLIGHT.include?(j["state"])

        target = j["target"] || {}
        running = @layout.running_release_id
        if j["state"] == "maintenance" && running != target["release_id"]
          return nil # the supervisor hasn't migrated yet (or refused): nothing to verify here
        end
        if %w[copyover verifying maintenance activated].include?(j["state"]) && (target["release_id"].nil? || running == target["release_id"] || j["live"])
          start_verification!(j)
          return "verifying"
        end
        recover_interrupted!
      end

      def start_verification!(j)
        @journal.transition!("verifying", detail: "Health verification of #{j.dig('target', 'release_id') || 'the update'} " \
                                                   "for #{@health.window_seconds}s (pid #{Process.pid}, boot #{@health.boot_id})",
                                          extra: { "verifying" => { "boot_id" => @health.boot_id, "pid" => Process.pid } })
        target = j["live"] ? j["target"].merge("release_id" => nil) : j["target"]
        @health.verify!(j.merge("target" => target)) { |state, report| verification_done(state, report) }
      end

      def verification_done(state, report)
        j = @journal.current or return
        failed = report["checks"].reject { |c| c["ok"] }
        if state == "healthy"
          id = @layout.running_release_id
          ident = @health.running_identity
          if activation_mode == "in_process"
            lkg_id = j["live"] ? j.dig("target", "release_id") : id
            @activator.record_last_known_good!(release_id: lkg_id, version: ident["version"], commit: j.dig("target", "commit"),
                                               schema: ident["schema"], deployment: j["id"])
          end
          @journal.finalize!(outcome: "healthy", detail: "Health verification passed for #{@health.window_seconds}s on YamiMUD #{YamiMUD::VERSION}",
                             extra: { "health" => report })
          reset_attempts!
          @notifications.announce("complete", version: YamiMUD::VERSION)
          @client.send_notification({ "event" => "deployment_completed", "release_id" => j.dig("target", "release_id"), "version" => YamiMUD::VERSION })
          Log.info("DEPLOYMENT verified healthy: #{j.dig('target', 'release_id')} (YamiMUD #{YamiMUD::VERSION})")
          @engine.events.publish(:deployment_verified, release_id: j.dig("target", "release_id"), deployment: j["id"])
          release_held_lock
        else
          detail = "Health verification failed: #{failed.map { |c| "#{c['name']} (#{c['detail']})" }.join('; ')}"
          note_failure!(j.dig("target", "release_id"), detail)
          @journal.transition!("failed", detail: detail, extra: { "health" => report })
          @engine.alert_staff("{bred}Deployment #{j['id']} failed verification: #{ANSI.escape(detail)}{x}")
          health_failed!(j, detail)
        end
      end

      # A release that failed its checks: back to the last known good one
      # when the policy allows and the data is compatible; otherwise stop
      # for an administrator.
      def health_failed!(j, detail)
        if @config["deployment.rollback_policy"] != "auto_on_crash"
          @journal.finalize!(outcome: "failed", detail: "#{detail}. Rollback policy is manual: administrator intervention required")
          release_held_lock
          return "failed"
        end
        target = @activator.last_known_good&.dig("release_id") || j["previous_release"]
        ok, why = target ? @activator.compatible?(target) : [false, "no last known good release"]
        unless ok && target != @layout.current_release_id
          @journal.finalize!(outcome: "failed", detail: "#{detail}. Automatic rollback impossible (#{why}): administrator intervention required " \
                                                         "(backup #{j['backup'] || 'none'})")
          release_held_lock
          return "failed"
        end
        request_activation("rollback", release_id: target, deployment: j["id"], reason: detail) do |res|
          if res["ok"] && !j["live"] && @engine.copyover&.available?
            @journal.transition!("rolled_back", detail: "Rolled back to #{target}; copyover into it")
            @journal.finalize!(outcome: "rolled_back", detail: "Automatic rollback to #{target} after failed verification")
            release_held_lock
            copyover_into(target, nil)
          elsif res["ok"]
            @journal.finalize!(outcome: "rolled_back", detail: "Automatic rollback to #{target} after failed verification" \
                                                               "#{j['live'] ? '' : ' (restart to run it)'}")
            release_held_lock
          else
            @journal.finalize!(outcome: "failed", detail: "#{detail}. Rollback refused: #{res['error']}")
            release_held_lock
          end
        end
        "rolling_back"
      end

      # An in-flight deployment found at boot that this process isn't the
      # new release of: the activation or the copyover was interrupted.
      def recover_interrupted!
        j = @journal.current
        return nil unless j && IN_FLIGHT.include?(j["state"])

        target = j.dig("target", "release_id")
        cur = @layout.current_release_id
        if activation_mode == "in_process"
          p = @activator.pointer
          if %w[activating activated].include?(p["state"]) && p["deployment"] == j["id"] && cur == target
            res = @activator.restore!(deployment: j["id"], reason: "interrupted deployment")
            @journal.finalize!(outcome: "rolled_back", detail: "Crash recovery restored current -> #{res['release_id'] || '(none)'}")
            Log.warn("DEPLOYMENT crash recovery restored release #{res['release_id']}")
            return "rolled_back"
          end
          prev = j["previous_release"]
          if prev && cur == target && prev != cur
            ok, why = @activator.compatible?(prev)
            if ok
              @layout.activate!(prev)
              @journal.finalize!(outcome: "rolled_back", detail: "Crash recovery restored current -> #{prev}")
              return "rolled_back"
            end
            @journal.finalize!(outcome: "failed", detail: "Interrupted deployment; rollback to #{prev} refused (#{why}): manual review required")
            return "failed"
          end
        end
        outcome = cur == j["previous_release"] ? "rolled_back" : "failed"
        @journal.finalize!(outcome: outcome, detail: "Interrupted deployment found at boot (current #{cur || '-'}): #{outcome == 'failed' ? 'manual review required' : 'previous release running'}")
        outcome
      end

      # -- status -------------------------------------------------------------------

      def status
        staged_id = @layout.list_staged.first
        meta = staged_id && pipeline.staged_meta(staged_id)
        {
          "enabled" => enabled?,
          "current_version" => YamiMUD::VERSION,
          "current_schema" => @activator.data_schema,
          "current_release" => @layout.current_release_id,
          "running_release" => @layout.running_release_id,
          "activation_mode" => activation_mode || "unavailable (sandboxed without supervisor)",
          "sandboxed" => Security::Landlock.active?,
          "repository" => @config["deployment.repository"],
          "branch" => @config["deployment.branch"],
          "channel" => @config["deployment.channel"],
          "locked" => @layout.locked?,
          "connected_players" => @engine.sessions.size,
          "copyover_available" => @engine.copyover&.available? == true,
          "copyover_capabilities" => Engine::Copyover.audit_capabilities(@engine),
          "last_check" => @last_check,
          "staged" => meta&.except("diff", "manifest"),
          "validation" => staged_id && pipeline.validation_for(staged_id)&.then do |v|
            v.merge("checks" => Array(v["checks"]).map { |c| c.slice("name", "ok", "detail").merge("detail" => c["detail"].to_s[0, 300]) })
          end,
          "scheduled" => @scheduled,
          "journal" => @journal.current,
          "pointer" => @activator.pointer,
          "last_known_good" => @activator.last_known_good,
          "health" => @health.report,
          "operations" => @operations.list(limit: 5),
          "releases" => @layout.list_releases,
          "backups" => (@engine.backups&.list || []).last(10).reverse,
          "failed_attempts" => attempts["failed"].to_i,
          "max_attempts" => @config["deployment.max_attempts"] || 3
        }
      end

      # Finished deployments, newest first, preceded by the one in flight.
      def history(limit: 20)
        done = @journal.history(limit: limit)
        cur = @journal.current
        return done unless cur && IN_FLIGHT.include?(cur["state"]) && done.none? { |e| e["id"] == cur["id"] }

        [cur, *done].first(limit.to_i.clamp(1, 200))
      end
      def logs(deployment_id: nil, limit: 100) = @journal.read_logs(deployment_id: deployment_id, limit: limit)
      def config_view = ConfigHelpers.redacted_config(@config, layout: @layout)
      def operation(id) = @operations.read(id)
      def cancel_operation(id, by:) = @operations.cancel(id, by: by)

      # -- attempts (persisted: a restart doesn't reset the circuit breaker) --

      def attempts = @journal.attempts
      def note_failure!(release_id, detail) = @journal.note_failure!(release_id, detail)
      def reset_attempts! = @journal.reset_attempts!

      private

      def tls_facts = { "front" => @engine.respond_to?(:tls_front?) ? @engine.tls_front? : true, "enabled" => @config["tls.enabled"] == true }

      def current_commit_sha
        rel = @layout.running_release_id
        (rel && @activator.registry(rel)&.dig("commit")) || @activator.last_known_good&.dig("commit")
      end

      def record_check(result, by)
        @last_check = result
        @journal.append_log("check", "Update check by #{by}: #{result['update_available'] ? "update available (#{result['name']})" : 'up to date'}")
        @engine.events.publish(:deployment_checked, result: result, by: by)
        result
      end

      def staged_recorded(meta, by)
        @journal.append_log(meta["release_id"], "Staged release #{meta['release_id']} (#{meta.dig('classification', 'category')}, " \
                                                "tree #{meta['digest'].to_s[0, 12]}) by #{by}")
        Log.audit("DEPLOYMENT FETCH #{meta['release_id']} (#{meta['digest'].to_s[0, 12]}) by #{by}")
      end

      def validated_recorded(res, by)
        ex = res["skip_exception"]
        @journal.append_log(res["release_id"], "Validation #{res['ok'] ? 'PASSED' : 'FAILED'} by #{by} for #{res['digest'].to_s[0, 12]}: " \
                                               "#{Array(res['errors']).join('; ')}#{ex ? " [test exception: #{ex['reason']}]" : ''}")
        Log.audit("DEPLOYMENT VALIDATE #{res['release_id']} (#{res['digest'].to_s[0, 12]}) ok=#{res['ok']} by #{by}" \
                  "#{ex ? " TEST EXCEPTION: #{ex['reason']}" : ''}")
      end

      def op_summary(op)
        r = op["result"] || {}
        case [op["kind"], op["state"]]
        when %w[check done] then r["update_available"] ? "Update available: #{r['name']} (#{r['commit'].to_s[0, 12]})." : "YamiMUD is up to date."
        when %w[versions done]
          list = Array(r["versions"])
          list.empty? ? "No releases or tags found." : "Releases: #{list.first(10).map { |v| v['tag'] || v['name'] }.join(', ')}"
        when %w[changes done]
          lines = ["#{r['name']} (#{r['commit'].to_s[0, 12]}): #{r['notes'].to_s.lines.first.to_s.strip[0, 200]}"]
          Array(r["commits"]).first(8).each { |c| lines << "  #{c['sha']} #{c['message']}" }
          lines.join("\n")
        when %w[fetch done] then "Staged release #{r['release_id']} (#{r.dig('classification', 'category')}, tree #{r['digest'].to_s[0, 12]})."
        when %w[validate done]
          "Validation of #{r['release_id']}: #{r['ok'] ? 'PASSED' : "FAILED (#{Array(r['errors']).first(3).join('; ')})"}."
        else "Deployment #{op['kind']} (#{op['id']}) failed: #{op['error']}"
        end
      end

      def tell(by, msg)
        name = by.to_s.sub(/\AStudio:/, "")
        char = @engine.world&.character(name)
        if char&.session
          char.session.send_line("{byellow}[update] #{ANSI.escape(msg)}{x}")
        elsif !by.to_s.start_with?("Studio:")
          @engine.alert_staff("{byellow}[update] #{ANSI.escape(msg)}{x}") if by.to_s.start_with?("scheduler", "auto")
        end
      rescue StandardError
        nil
      end

      def refuse_while_in_flight!
        j = @journal.current
        return unless j && IN_FLIGHT.include?(j["state"])

        raise Error, "deployment #{j['id']} is still #{j['state']}; wait for it to finish (or be rolled back)"
      end

      def inbox_path!(src)
        path = File.expand_path(src.to_s, @layout.inbox_dir)
        raise ValidationError, "local sources must be placed in #{@layout.inbox_dir}" unless path.start_with?("#{File.expand_path(@layout.inbox_dir)}/")
        raise ValidationError, "no such file in the inbox: #{File.basename(path)}" unless File.exist?(path)

        path
      end

      def config_fingerprint
        p = @config.path
        p && File.file?(p) ? { "path" => p, "sha256" => Digest::SHA256.file(p).hexdigest } : { "path" => p, "sha256" => nil }
      end

      def pins_fingerprint
        path = Content::Pinning.lock_path(@config)
        File.file?(path) ? Digest::SHA256.file(path).hexdigest : nil
      end

      def begin_deployment!(meta, val, by:, mode:, category:, live:)
        dep = "dep-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
        @journal.start_transaction!(
          id: dep, by: by, category: category, previous_release: @layout.current_release_id,
          target: { "release_id" => meta["release_id"], "version" => meta["version"], "commit" => meta["commit"],
                    "schema" => meta["schema"], "digest" => val["digest"] },
          extra: { "mode" => mode, "live" => live, "config" => config_fingerprint, "content_pins" => pins_fingerprint,
                   "last_known_good" => @activator.last_known_good&.dig("release_id"),
                   "validation" => val.slice("validated_at", "validated_by", "skip_exception") }
        )
        dep
      end

      def fail_deployment!(detail)
        return unless @journal.current

        note_failure!(@journal.current.dig("target", "release_id"), detail)
        @journal.finalize!(outcome: "failed", detail: detail)
      end

      def release_held_lock
        @layout.release_lock(@held_lock)
        @held_lock = nil
      end

      # The deployment lock's descriptor survives the copyover exec; the new
      # process adopts it and lets it go when verification ends.
      def adopt_lock_from_copyover
        fd = @engine.copyover_report&.dig("deployment", "lock_fd")
        return unless fd

        @held_lock = IO.for_fd(fd.to_i, autoclose: true)
        @held_lock.close_on_exec = true
      rescue ArgumentError, SystemCallError
        @held_lock = nil
      end

      # Sends an activation request to the supervisor and waits for its
      # answer without blocking the loop (or carries it out right here, in
      # in-process mode). The block runs on the loop with the response.
      def request_activation(kind, release_id:, deployment:, digest: nil, reason: nil, &cont)
        Faults.check!(:deployment_activation, kind: kind, release_id: release_id)
        if activation_mode == "in_process"
          res = begin
            @activator.handle({ "kind" => kind, "release_id" => release_id, "digest" => digest, "deployment" => deployment, "reason" => reason })
          rescue StandardError => e
            { "ok" => false, "error" => e.message }
          end
          cont.call(res)
          return
        end
        rid = Activator.write_request!(@layout, kind: kind, deployment: deployment, release_id: release_id, digest: digest, reason: reason)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        task = nil
        task = @engine.scheduler.every(0.1, name: "deployment activation #{rid}") do
          res = Activator.read_response(@layout, rid)
          if res.nil? && Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > REQUEST_TIMEOUT
            res = { "ok" => false, "error" => "the supervisor did not answer within #{REQUEST_TIMEOUT}s" }
            FileUtils.rm_f(File.join(@layout.requests_dir, "#{rid}.json"))
          end
          next unless res

          task.cancel!
          cont.call(res)
        end
      end

      def activation_done(res, meta, content:, live:, skip_exec:, by:)
        id = meta["release_id"]
        unless res["ok"]
          fail_deployment!("activation refused: #{res['error']}")
          release_held_lock
          @engine.alert_staff("{bred}Deployment of #{id} failed: #{ANSI.escape(res['error'].to_s)}{x}")
          @last_apply = { "ok" => false, "error" => res["error"] }
          return
        end
        @journal.transition!("activated", detail: "current -> #{id} (previous #{res['previous'] || 'none'})",
                                          extra: { "activated_at" => Time.now.utc.iso8601 })
        Log.audit("DEPLOYMENT ACTIVATE #{id} by #{by}")
        @engine.events.publish(:deployment_activated, release_id: id, version: meta["version"], by: by)
        prune_releases
        prev_root = res["previous"] && @layout.release_path(res["previous"])
        content = Content::Transaction.new(@engine, new_root: @layout.release_path(id), changes: meta.dig("classification", "pack_changes"),
                                                    old_root: prev_root, approve_pins: content.approve_pins)
        if live
          begin
            rep = content.apply!
            @journal.transition!("activated", detail: "Live content reload: #{Array(rep['reloaded']).join(', ')} (#{rep['mode']})", extra: { "content" => rep })
            @last_apply = { "ok" => true, "mode" => "live_reload", "release_id" => id, "reloaded_packs" => rep["reloaded"],
                            "backup" => @journal.current&.dig("backup"), "deployment" => @journal.current&.dig("id") }
            start_verification!(@journal.current)
          rescue StandardError, ScriptError => e
            undo_activation!(e.message)
            @last_apply = { "ok" => false, "error" => e.message }
          end
          return
        end
        if content.mode == "copy"
          begin
            content.stage_files!
          rescue StandardError => e
            undo_activation!("content files: #{e.message}")
            @last_apply = { "ok" => false, "error" => e.message }
            return
          end
        end
        @pending_content = content
        if skip_exec || !@engine.copyover&.available?
          @journal.transition!("activated", detail: "Release activated; it runs from the next restart (no copyover in this process)")
          @last_apply = { "ok" => true, "mode" => "staged_restart_required", "release_id" => id,
                          "backup" => @journal.current&.dig("backup"), "executable" => @layout.executable_for(id),
                          "deployment" => @journal.current&.dig("id") }
          release_held_lock
          return
        end
        @journal.transition!("copyover", detail: "Executing copyover into #{@layout.executable_for(id)}")
        @last_apply = { "ok" => true, "mode" => "copyover", "release_id" => id, "deployment" => @journal.current&.dig("id") }
        copyover_into(id, @journal.current&.dig("id"))
      end

      def copyover_into(release_id, dep)
        target_bin = @layout.executable_for(release_id)
        Faults.check!(:deployment_copyover, release_id: release_id)
        info = { "id" => dep, "release_id" => release_id }
        if @held_lock
          @held_lock.close_on_exec = false
          info["lock_fd"] = @held_lock.fileno
        end
        @engine.copyover.perform!(by: "deployment", command: build_target_restart_command(target_bin), deployment: info,
                                  extra_fds: @held_lock ? [@held_lock.fileno] : [])
      rescue StandardError => e
        @held_lock&.close_on_exec = true
        @last_apply = { "ok" => false, "error" => "copyover failed: #{e.message}" }
        undo_activation!("copyover failed: #{e.message}") if dep
        raise unless dep
      end

      # Puts back what an activation changed (the link, content files and
      # pins), then marks the deployment failed. Never touches player data.
      def undo_activation!(why)
        dep = @journal.current&.dig("id")
        @pending_content&.revert_files!
        @pending_content = nil
        request_activation("restore", release_id: nil, deployment: dep, reason: why) do |res|
          detail = "#{why}; #{res['ok'] ? "current restored to #{res['release_id'] || 'the previous release'}" : "restore failed: #{res['error']}"}"
          fail_deployment!(detail)
          release_held_lock
          @engine.alert_staff("{bred}Deployment failed: #{ANSI.escape(detail)}{x}")
        end
      end

      def prune_releases
        keep = [@journal.current&.dig("previous_release"), @activator.last_known_good&.dig("release_id"),
                @activator.pointer["previous"]] + @layout.list_releases.select { |r| @activator.registry(r)&.dig("baseline") }
        return unless activation_mode == "in_process"

        @layout.prune_releases!(retention: @config["deployment.release_retention"] || 5, keep: keep)
      rescue StandardError => e
        Log.warn("release retention: #{e.message}")
      end

      def create_deployment_backup!(dep)
        if @config["deployment.require_backup"] == false
          @journal.transition!("backing_up", detail: "No backup (deployment.require_backup: false)")
          return nil
        end
        @journal.transition!("backing_up", detail: "Creating verified pre-deployment backup")
        @engine.save_all!
        path = @engine.backups.snapshot!("pre-deploy-#{dep[-6, 6]}")
        name = File.basename(path)
        fsck = @engine.backups.check(name)
        raise StorageError, "pre-deployment backup #{name} failed integrity check (#{fsck.errors} error(s))" unless fsck.ok?

        @journal.append_log(dep, "Verified backup created: #{name}")
        @journal.transition!("backing_up", detail: "Backup #{name} verified", extra: { "backup" => name })
        name
      end

      # Migrations: never hot. Announce, refuse new logins, save, back up
      # and verify, then ask the supervisor to stop the server, migrate with
      # the candidate, check the data, and only then start it.
      def start_maintenance!(meta, val, by:, mode:)
        unless mode == "supervisor"
          raise ValidationError, "a migration needs maintenance under the deployment supervisor (bin/yamimud-supervisor). Without it: " \
                                 "stop the server, back up, activate the release and run its bin/yamimud --migrate before starting it."
        end
        lock = @layout.acquire_lock(what: "maintenance #{meta['release_id']} by #{by}")
        dep = begin_deployment!(meta, val, by: by, mode: mode, category: "migration", live: false)
        @notifications.announce("maintenance", reason: "data migration to #{meta['version'] || meta['release_id']}; the server restarts")
        @engine.maintenance!("deployment #{dep}")
        backup = create_deployment_backup!(dep)
        @engine.save_all!
        @journal.transition!("maintenance", detail: "Offline migration requested (backup #{backup || 'none'})", extra: { "backup" => backup })
        Activator.write_request!(@layout, kind: "maintenance", deployment: dep, release_id: meta["release_id"], digest: val["digest"],
                                          reason: "migration #{meta.dig('classification', 'current_schema')} -> #{meta['schema']}")
        Log.audit("DEPLOYMENT MAINTENANCE #{meta['release_id']} (#{val['digest'][0, 12]}) by #{by}")
        @engine.request_shutdown("deployment maintenance (#{dep})", delay: (@config["deployment.maintenance_countdown"] || 10).to_i)
        @layout.release_lock(lock)
        { "ok" => true, "mode" => "maintenance", "release_id" => meta["release_id"], "deployment" => dep, "backup" => backup }
      rescue StandardError
        @layout.release_lock(lock) if lock
        @engine.maintenance!(nil)
        raise
      end

      def build_target_restart_command(target_bin)
        cmd = Array(@engine.restart_command).dup
        return [RbConfig.ruby, target_bin] if cmd.empty?

        cmd[1] = target_bin
        cmd
      end

      def studio_publish_busy?
        ws = @engine.respond_to?(:workspace) ? @engine.workspace : nil
        ws.respond_to?(:busy?) && ws.busy?
      rescue StandardError
        true
      end

      def check_attempt_limit!
        max = (@config["deployment.max_attempts"] || 3).to_i
        return if max <= 0 || attempts["failed"].to_i < max

        raise Error, "maximum deployment attempts (#{max}) reached (last: #{attempts.dig('last_failure', 'detail')}); " \
                     "resolve the failure, then 'update reset-attempts'"
      end

      def attempt_automatic_deploy!(info)
        return unless in_maintenance_window?
        return if @operations.busy? || @journal.current

        fetch_async(ref: info["commit"] || info["ref"], by: "auto") do |op|
          next unless op["state"] == "done"
          next if op.dig("result", "classification", "requires_approval")

          validate_async(release_id: op.dig("result", "release_id"), by: "auto") do |v|
            next unless v["state"] == "done" && v.dig("result", "ok") && in_maintenance_window?

            countdown = (@config["deployment.countdown_seconds"] || 60).to_i
            schedule(delay_seconds: countdown, by: "auto", release_id: v.dig("result", "release_id"), hotboot: true)
          end
        end
      end

      public

      # A UTC window "HH:MM-HH:MM"; no window means any time. A window that
      # can't be read never allows an automatic deployment.
      def in_maintenance_window?(now = Time.now.utc)
        win = @config["deployment.maintenance_window"].to_s.strip
        return true if win.empty?

        m = win.match(/\A(\d{2}):(\d{2})-(\d{2}):(\d{2})\z/)
        return false unless m && m[1].to_i < 24 && m[3].to_i < 24 && m[2].to_i < 60 && m[4].to_i < 60

        cur = now.hour * 60 + now.min
        s = m[1].to_i * 60 + m[2].to_i
        e = m[3].to_i * 60 + m[4].to_i
        s <= e ? cur.between?(s, e) : (cur >= s || cur <= e)
      end
    end
  end
end
