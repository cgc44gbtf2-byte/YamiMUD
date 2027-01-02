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
      EXIT_RESTART = 75 # bin/yamimud's exit status when a deployment needs a clean restart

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
        # (a supervisor that adopted this server after the first one died
        # lists the original's pid among its own)
        (doc["pid"] == pid || Array(doc["pids"]).include?(pid)) && Time.now.utc - Time.parse(doc["heartbeat_at"].to_s) < 10
      rescue StandardError
        false
      end

      # -- boot ---------------------------------------------------------------

      # Called at the end of Engine#boot!.
      def on_boot!
        # (a supervised server always beats: the supervisor's watchdog
        # needs it, deployments enabled or not)
        @health.start_heartbeat! if ENV["YAMIMUD_SUPERVISOR_PID"].to_i.positive?
        return unless enabled?

        @layout.ensure_engine_directories!
        adopt_lock_from_copyover
        @operations.reconcile!
        reconcile_requests!
        if activation_mode == "in_process"
          @activator.recover!
          @activator.register_baseline! if @layout.current_release_id.nil? && @config["deployment.register_baseline"] != false
        end
        @health.start_heartbeat!
        verify_startup_health!
        start_background_checks!
        refresh_content_digests!
      end

      # Requests a previous process wrote and never saw answered are
      # cancelled: nobody waits for them any more, so they must never be
      # carried out.
      def reconcile_requests!
        Dir.glob(File.join(@layout.requests_dir, "req-*.json")).each do |f|
          id = File.basename(f, ".json")
          doc = JSON.parse(File.read(f)) rescue {} # rubocop:disable Style/RescueModifier
          next if doc["kind"] == "maintenance"

          Activator.cancel_request!(@layout, id)
        end
      rescue SystemCallError => e
        Log.warn("deployment requests: #{e.message}")
      end

      # The digests of the packs this server runs (status, health), computed
      # by a background thread.
      # Returns the generation number of this computation (a later one
      # always wins; an earlier one finishing late never overwrites it).
      def refresh_content_digests!
        dir = File.expand_path(@config.path_for("game.content_dir").to_s)
        packs = Array(@config["game.content_packs"]).map(&:to_s)
        gen = (@digest_gen = @digest_gen.to_i + 1)
        Security::Guard.privileged do
          Thread.new do
            out = packs.to_h do |n|
              d = File.join(dir, n)
              [n, File.directory?(d) ? Content::Pinning.digest(d).first : nil]
            end
            @content_digests = { "computed_at" => Time.now.utc.iso8601, "packs" => out, "gen" => gen } if gen == @digest_gen
          rescue StandardError => e
            @content_digests = { "error" => e.message, "gen" => gen } if gen == @digest_gen
          end
        end
        gen
      end

      attr_reader :content_digests

      def start_background_checks!
        return unless enabled? && @config["deployment.auto_check"] && !@config["deployment.repository"].to_s.strip.empty?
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
        local_source = local_source!(local_source) if local_source
        @operations.start("fetch", { "ref" => ref, "expected_sha256" => expected_sha256, "local_source" => local_source,
                                     "tls" => tls_facts }, by: by, &done)
      end

      # Stages a release from this machine: a directory or a .zip,
      # .tar.gz, .tgz or .tar in the inbox or another approved directory
      # (deployment.local_sources). Nothing is asked of any network. as: the
      # release's id; without one, the version it holds ("v1.1.0").
      def import_async(source, by: "system", as: nil, expected_sha256: nil, &done)
        require_enabled!
        refuse_while_in_flight!
        path = local_source!(source)
        raise ValidationError, "invalid release id: #{as}" unless as.nil? || @layout.valid_release_id?(as.to_s)

        Log.audit("DEPLOYMENT IMPORT #{path} by #{by}")
        @operations.start("fetch", { "ref" => as, "expected_sha256" => expected_sha256, "local_source" => path, "name_by_version" => true,
                                     "tls" => tls_facts }, by: by, &done)
      end

      # The inbox, and the directories the operator approved.
      def local_source_dirs = [@layout.inbox_dir, *@layout.local_source_dirs]

      # What 'update import' could take: [{"name", "path", "kind", "bytes"}].
      def local_releases
        require_enabled!
        @layout.ensure_engine_directories!
        local_source_dirs.flat_map do |dir|
          Dir.children(dir).sort.filter_map do |n|
            path = File.join(dir, n)
            next if n.start_with?(".") || File.symlink?(path)

            if File.directory?(path) then File.file?(File.join(path, "lib", "yamimud", "version.rb")) ? { "name" => n, "path" => path, "kind" => "directory" } : nil
            elsif n.match?(Pipeline::ARCHIVES) then { "name" => n, "path" => path, "kind" => "archive", "bytes" => File.size(path) }
            end
          end
        rescue SystemCallError
          []
        end
      end

      # (blocking: tools and tests; the snapshot is taken right here)
      def validate(release_id: nil, by: "system", run_tests: nil, skip_reason: nil)
        require_enabled!
        @layout.with_lock(what: "validate by #{by}") do
          @layout.ensure_engine_directories!
          snap = File.join(@layout.snapshots_dir, "validate-#{SecureRandom.hex(4)}")
          Snapshot.capture!(@engine.store, @engine.data_dir, snap) if @engine.store
          res = pipeline.validate(release_id: release_id, by: by, run_tests: run_tests, skip_reason: skip_reason,
                                  snapshot: @engine.store ? snap : nil, fingerprint: fingerprint)
          validated_recorded(res, by)
          res
        ensure
          Snapshot.remove!(snap) if snap
        end
      end

      # The candidate runs against a verified copy of a consistent snapshot
      # of the production data, taken first by the writer (never the live
      # files); the snapshot is removed when the validation ends.
      def validate_async(release_id: nil, by: "system", run_tests: nil, skip_reason: nil, &done)
        require_enabled!
        id = pipeline.staged_meta!(release_id)["release_id"]
        params = { "release_id" => id, "run_tests" => run_tests, "skip_reason" => skip_reason, "fingerprint" => fingerprint }
        return @operations.start("validate", params, by: by, &done) if @config["deployment.validation.snapshot"] == false

        op = @operations.reserve!("validate", by: by)
        capture_snapshot("validate") do |rec, err|
          @operations.unreserve!
          if err
            tell(by, "Validation of #{id} not started: no consistent data snapshot (#{err.message})")
            @operations.fail_reserved!(op, "no consistent data snapshot: #{err.message}")
          else
            begin
              @operations.start("validate", params.merge("snapshot" => rec["path"]), by: by, id: op["id"], &done)
            rescue StandardError => e
              Snapshot.remove!(rec["path"])
              @operations.fail_reserved!(op, e.message)
              tell(by, "Validation of #{id} not started: #{e.message}")
            end
          end
        end
        op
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
      # administrator approved (when given, it must be this exact tree; pin
      # changes need it). Returns at once ("preparing"): the expensive part
      # (re-hashing the tree, the verified backup, content preparation) runs
      # in a background worker, then the activation happens on the loop.
      # The admin who asked is told how it ends.
      def apply(by: "system", release_id: nil, hotboot: false, approve_migration: false, skip_exec: false,
                approve_content_pins: false, approval: nil, approve_expansion: false)
        require_enabled!
        check_attempt_limit!
        refuse_while_in_flight!
        raise Error, "a #{@operations.busy_kind} operation is running (#{@operations.busy_id}); wait for it or cancel it" if @operations.busy?

        meta, val = approved_release!(release_id, approval, by: by)
        id = meta["release_id"]
        digest = val["digest"]
        if approve_content_pins && approval.to_s != digest
          raise ValidationError, "content pin approval is bound to one validated release: approve it with --approve #{digest}"
        end
        cls = meta["classification"] || {}
        mode = activation_mode
        raise Error, "this server runs in the Landlock sandbox without a deployment supervisor: start it with bin/yamimud-supervisor" unless mode

        expansions = expansion_gate!(meta, val, approve_expansion: approve_expansion, hotboot: hotboot)
        if cls["category"] == "migration"
          raise ValidationError, "Migration update (#{Array(cls['reasons']).join(', ')}) requires explicit approval (--approve-migration)." unless approve_migration
          raise ValidationError, "a migration release can't be hot-booted: it runs only through maintenance (update apply --approve-migration)" if hotboot

          return start_maintenance!(meta, val, by: by, mode: mode, approve_pins: approve_content_pins, expansions: expansions)
        end
        return start_maintenance!(meta, val, by: by, mode: mode, approve_pins: approve_content_pins, expansions: expansions) unless expansions.empty?
        raise Error, "cannot deploy while a Studio draft publish is in progress; retry shortly" if studio_publish_busy?

        if by.to_s.start_with?("auto", "scheduled:auto") && !in_maintenance_window?
          raise Error, "automatic deployment refused outside the maintenance window (#{@config['deployment.maintenance_window']})"
        end
        live = !hotboot && cls["live_reload_eligible"] && @config["deployment.live_reload_content"] != false
        content = content_transaction(meta, val, approve_pins: approve_content_pins, deployment: nil)
        problems = content.conflicts
        raise ValidationError, "deployment refused: #{problems.join('; ')}" unless problems.empty?

        lock = @layout.acquire_lock(what: "apply #{id} by #{by}")
        dep = nil
        begin
          dep = begin_deployment!(meta, val, by: by, mode: mode, category: cls["category"], live: live)
          @held_lock = lock
          plan = { meta: meta, val: val, live: live, skip_exec: skip_exec, by: by, dep: dep, approve_pins: approve_content_pins,
                   content_mode: content.mode, packs: content.changed }
          op = prepare!(plan, backup: @config["deployment.require_backup"] != false) { |prep| prepared(plan, prep) }
        rescue StandardError => e
          @held_lock = nil
          @layout.release_lock(lock)
          fail_deployment!(e.message) if dep
          raise
        end
        { "ok" => true, "mode" => "preparing", "release_id" => id, "deployment" => dep, "operation" => op,
          "live" => live ? true : false }
      end

      def hotboot(by: "system", release_id: nil, approve_migration: false, approval: nil, approve_content_pins: false, approve_expansion: false)
        apply(by: by, release_id: release_id, hotboot: true, approve_migration: approve_migration, approval: approval,
              approve_content_pins: approve_content_pins, approve_expansion: approve_expansion)
      end

      def schedule(delay_seconds:, by: "system", release_id: nil, hotboot: true, approve_migration: false, approval: nil, approve_expansion: false)
        require_enabled!
        delay = Integer(delay_seconds, exception: false)
        raise ValidationError, "schedule delay must be a non-negative integer (seconds)" unless delay && delay >= 0

        cancel(by: by, silent: true) if @scheduled
        meta, val = approved_release!(release_id, approval.to_s.empty? ? nil : approval, by: by)
        @scheduled = { "release_id" => meta["release_id"], "digest" => val["digest"], "scheduled_by" => by,
                       "scheduled_at" => Time.now.utc.iso8601, "execute_at" => (Time.now + delay).utc.iso8601,
                       "remaining" => delay, "hotboot" => hotboot, "approve_migration" => approve_migration,
                       "approve_expansion" => approve_expansion }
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
                  approve_migration: spec["approve_migration"], approval: spec["digest"], approve_expansion: spec["approve_expansion"])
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
      # A content transaction left open (held for an administrator) is put
      # back with it.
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
        gone = ContentUndo.packs_missing(@config, @layout, target)
        unless gone.empty?
          raise ValidationError, "#{target} does not have the content packs #{gone.join(', ')} and would not start with them. Take them out of " \
                                 "game.content_packs, restart, and roll back then. What is saved of them stays in the data and is there again when they are."
        end
        lock = @layout.acquire_lock(what: "rollback by #{by}")
        dep = "rb-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
        @journal.start_transaction!(id: dep, target: { "release_id" => target, "schema" => Activator.release_facts(@layout.release_path(target))["schema"] },
                                    previous_release: cur, by: by, category: "rollback", extra: { "mode" => mode })
        @engine.save_all!
        @held_lock = lock
        ct_ok, ct_detail = ContentState.revert!(@layout, reason: "rollback by #{by}")
        @journal.append_log(dep, "content: #{ct_detail}")
        unless ct_ok
          @journal.finalize!(outcome: "failed", detail: "rollback refused: the open content transaction can't be reverted (#{ct_detail})")
          release_held_lock
          raise Error, "rollback refused: #{ct_detail}"
        end
        # past completed deployments: their content and pins go
        # back with the code, or the rollback is refused (never old code
        # with new content, or packs that don't match their pins)
        undo = ContentUndo.plan(config: @config, layout: @layout, journal: @journal, from: cur, to: target)
        unless undo["ok"]
          detail = "the content that goes with #{target} can't be restored: #{undo['problems'].first(5).join('; ')}"
          @journal.finalize!(outcome: "failed", detail: "rollback refused: #{detail}")
          release_held_lock
          raise ValidationError, "Rollback to #{target} refused: #{detail}. Deploy #{target} again instead (update fetch/validate/apply, " \
                                 "approving its pins), or restore the packs and content.lock by hand."
        end
        # the packs put back must know every expansion the world
        # has had (copy mode: the undo records' packs, not the release's)
        back = undo["packs"].to_h { |n, p| [n, p["dir"]] }.compact
        unknown = back.empty? ? [] : @activator.expansions_unknown_to(@layout.release_path(target), packs: back)
        unless unknown.empty?
          detail = "the world was expanded by #{unknown.join(', ')}, which the content packs that would be put back don't have " \
                   "(the world can't go back to before an expansion except by restoring its pre-expansion backup)"
          @journal.finalize!(outcome: "failed", detail: "rollback refused: #{detail}")
          release_held_lock
          raise ValidationError, "Rollback to #{target} refused: #{detail}. Stop the server and restore the pre-expansion backup " \
                                 "offline (bin/yamimud --restore NAME) if the world really must go back."
        end
        u_ok, u_detail = ContentUndo.apply!(config: @config, layout: @layout, plan: undo, id: dep)
        @journal.append_log(dep, "content: #{u_detail}")
        unless u_ok
          @journal.finalize!(outcome: "failed", detail: "rollback refused: #{u_detail}")
          release_held_lock
          raise Error, "rollback refused: #{u_detail}"
        end
        request_activation("rollback", release_id: target, deployment: dep, reason: "rollback by #{by}") do |res|
          if res["ok"]
            Faults.crash_point!("rollback:activated") # (the link has moved; nothing after it has run)
            ContentUndo.finish!(@layout, id: dep, keep: undo_keep)
            record_rollback_target!(target, dep)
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
            tell(by, "Rolled back to #{target}.")
          else
            _, back = ContentState.revert!(@layout, reason: "rollback refused: #{res['error']}") if ContentState.read(@layout)&.dig("id") == dep
            @journal.finalize!(outcome: "failed", detail: "rollback refused: #{res['error']}#{back ? " (content: #{back})" : ''}")
            release_held_lock
            tell(by, "Rollback to #{target} refused: #{res['error']}")
          end
        end
        { "ok" => true, "from" => cur, "to" => target, "path" => @layout.release_path(target), "deployment" => dep }
      end

      # After a rollback: last known good follows it when the target was
      # verified before (or is the baseline), so an automatic rollback later
      # never goes "back" to the release that was rolled away from.
      def record_rollback_target!(target, dep)
        @journal.append_log(dep, ContentUndo.record_target!(@activator, @layout, target))
      end

      # -- after a copyover or a restart ----------------------------------------

      # Picks up a deployment in flight: verifies a new release, or recovers
      # from an interruption. A live content update is verified only in the
      # process that reloaded it: found at a start, it was interrupted.
      def verify_startup_health!
        j = @journal.current
        return nil unless j && IN_FLIGHT.include?(j["state"])
        return finish_confirmed!(j) if @activator.confirmed?(j["id"])

        target = j["target"] || {}
        running = @layout.running_release_id
        if j["state"] == "maintenance"
          mig = Migration.current(@layout)
          return nil if mig && mig["id"] == j["id"] && Migration.incomplete?(mig) && running != target["release_id"]
          # (the supervisor hasn't migrated yet, or refused: nothing to verify here)
          return recover_interrupted! if running != target["release_id"]
        end
        # Only the start the deployment asked for is verified; a start that
        # merely finds it in flight (a crash or a power loss mid-window)
        # recovers it instead (Recovery.continuing?).
        cont, = Recovery.continuing?(@layout, j["id"], running, @engine.copyover_report&.dig("deployment", "id"))
        if cont && !j["live"] && %w[copyover verifying confirming maintenance activated].include?(j["state"]) &&
           (target["release_id"].nil? || running == target["release_id"])
          start_verification!(j)
          return "verifying"
        end
        recover_interrupted!
      end

      def start_verification!(j)
        @journal.transition!("verifying", detail: "Health verification of #{j.dig('target', 'release_id') || 'the update'} " \
                                                   "for #{@health.window_seconds}s (pid #{Process.pid}, boot #{@health.boot_id})",
                                          extra: { "verifying" => { "boot_id" => @health.boot_id, "pid" => Process.pid }, "restart_pending" => nil })
        target = j["live"] ? j["target"].merge("release_id" => nil) : j["target"]
        @health.verify!(j.merge("target" => target)) { |state, report| verification_done(state, report) }
      end

      def verification_done(state, report)
        j = @journal.current or return
        failed = report["checks"].reject { |c| c["ok"] }
        # A rollback that rebooted into its target is over once the
        # target is healthy: the supervisor confirms deployments, not
        # rollbacks, so waiting for it never ended.
        return rolled_back_healthy(j, report) if state == "healthy" && j["category"] == "rollback" && activation_mode == "supervisor"

        if state == "healthy" && activation_mode == "supervisor"
          # The supervisor has the last word: its own window (heartbeats
          # throughout) must end too. Until it records the release as last
          # known good (and commits the content), the deployment isn't done;
          # if the server dies meanwhile, the supervisor rolls it back.
          @journal.transition!("confirming", detail: "Healthy for #{@health.window_seconds}s; waiting for the supervisor to confirm",
                                             extra: { "health" => report })
          wait_for_supervisor!(j, report)
          return
        end
        if state == "healthy"
          healthy_done(j, report, confirmed: false)
        else
          detail = "Health verification failed: #{failed.map { |c| "#{c['name']} (#{c['detail']})" }.join('; ')}"
          note_failure!(j.dig("target", "release_id"), detail)
          @journal.transition!("failed", detail: detail, extra: { "health" => report })
          @engine.alert_staff("{bred}Deployment #{j['id']} failed verification: #{ANSI.escape(detail)}{x}")
          tell(j["by"], "Deployment #{j['id']} failed verification: #{detail}")
          health_failed!(j, detail)
        end
      end

      def rolled_back_healthy(j, report)
        target = j.dig("target", "release_id")
        @journal.finalize!(outcome: "rolled_back", detail: "Rolled back from #{j['previous_release'] || 'unknown'} to #{target}; healthy for " \
                                                           "#{@health.window_seconds}s", extra: { "health" => report })
        Log.info("DEPLOYMENT rolled back: #{target} runs and is healthy (YamiMUD #{YamiMUD::VERSION})")
        tell(j["by"], "Rolled back to #{target}: it runs and is healthy.")
        release_held_lock
        refresh_content_digests!
      end

      def wait_for_supervisor!(j, report)
        task = nil
        task = @engine.scheduler.every(0.5, name: "deployment confirmation") do
          cur = @journal.current
          if cur.nil? || cur["id"] != j["id"] || cur["state"] != "confirming"
            task.cancel!
          elsif supervisor_finished?(j["id"])
            task.cancel!
            healthy_done(cur, report, confirmed: true)
          end
        end
      end

      # The supervisor has not only recorded the deployment as last
      # known good (its commit point) but finished everything after it:
      # its completion mark, and no open content transaction left for this
      # deployment. Until then the journal stays "confirming".
      def supervisor_finished?(dep_id)
        @activator.completed?(dep_id) && !(ContentState.open?(@layout) && ContentState.read(@layout)&.dig("id") == dep_id)
      end

      # The end of a healthy deployment. confirmed: the supervisor recorded
      # it as last known good and committed its content (supervisor mode);
      # otherwise (in-process) both are done here.
      def healthy_done(j, report, confirmed:)
        committed = false
        unless confirmed
          ident = @health.running_identity
          lkg_id = j["live"] ? j.dig("target", "release_id") : @layout.running_release_id
          # the commit point first: once last known good names this
          # deployment it is complete, and an interruption anywhere after
          # this line is finished at the next start, never rolled back
          @activator.record_last_known_good!(release_id: lkg_id, version: ident["version"], commit: j.dig("target", "commit"),
                                             schema: ident["schema"], deployment: j["id"])
          Faults.crash_point!("deployment:confirmed")
          if ContentState.read(@layout)&.dig("id") == j["id"]
            committed = ContentState.commit!(@layout, remove: ->(del) { Security::Guard.privileged { Thread.new { del.call } } }, keep: undo_keep)
          end
          @activator.mark_completed!(j["id"]) # (in-process the server is its own supervisor)
        end
        @journal.finalize!(outcome: "healthy", detail: "Health verification passed for #{@health.window_seconds}s on YamiMUD #{YamiMUD::VERSION}" \
                                                       "#{confirmed ? '; confirmed by the supervisor (last known good, content committed)' : ''}" \
                                                       "#{committed ? '; content transaction committed' : ''}",
                           extra: { "health" => report })
        reset_attempts!
        @notifications.announce("complete", version: YamiMUD::VERSION)
        notify_async({ "event" => "deployment_completed", "release_id" => j.dig("target", "release_id"), "version" => YamiMUD::VERSION })
        Log.info("DEPLOYMENT verified healthy: #{j.dig('target', 'release_id')} (YamiMUD #{YamiMUD::VERSION})")
        @engine.events.publish(:deployment_verified, release_id: j.dig("target", "release_id"), deployment: j["id"])
        tell(j["by"], "Deployment #{j['id']} of #{j.dig('target', 'release_id')} verified healthy.")
        release_held_lock
        prune_releases
        refresh_content_digests!
      end

      # A release that failed its checks. The content it brought is put back
      # first (a live update's packs are reloaded from their previous files;
      # files and pins are restored); then back to the last known good
      # release when the policy allows and the data is compatible;
      # otherwise it stops for an administrator. When this process can't
      # trust its registries any more, it restarts (EXIT_RESTART).
      def health_failed!(j, detail)
        restart = false
        if j["live"]
          # A live update is put back whatever the rollback policy: its packs
          # (in this process), files and pins, and the link (which, in
          # release mode, is where the content comes from). Nothing else
          # changed, so there is nothing for an administrator to decide.
          begin
            Content::Transaction.revert_live!(@engine, reloaded: j.dig("content", "reloaded"), old_dirs: j.dig("content", "old_dirs") || {},
                                                       mode: j.dig("content", "mode"), reason: detail)
          rescue Content::Transaction::RestartRequired => e
            restart = true
            @journal.append_log(j["id"], "content: #{e.message}")
          end
          @journal.transition!("rolling_back", detail: "Putting the live update back: #{detail}")
          request_activation("restore", release_id: nil, deployment: j["id"], reason: detail) do |res|
            if res["ok"]
              @journal.finalize!(outcome: "rolled_back", detail: "Live content update put back (packs, files, pins; current -> " \
                                                                 "#{res['release_id'] || 'the previous release'}) after failed verification")
            else
              @journal.finalize!(outcome: "failed", detail: "#{detail}. The content was put back but the link could not be: #{res['error']}")
            end
            release_held_lock
            restart_now!("the previous content could not be restored in-process") if restart
          end
          return "rolling_back"
        elsif @config["deployment.rollback_policy"] != "auto_on_crash"
          ContentState.note!(@layout, "held" => true, "held_reason" => detail) if ContentState.read(@layout)&.dig("id") == j["id"]
        else
          ok, ct = ContentState.revert!(@layout, reason: detail)
          @journal.append_log(j["id"], "content: #{ct}")
          restart = true unless ok
        end
        if @config["deployment.rollback_policy"] != "auto_on_crash"
          @journal.finalize!(outcome: "failed", detail: "#{detail}. Rollback policy is manual: administrator intervention required" \
                                                         "#{j['live'] ? ' (the live content update was put back)' : ''}")
          release_held_lock
          restart_now!("the previous content could not be restored in-process") if restart
          return "failed"
        end
        # back to the release this deployment replaced (its content
        # was just put back with it), else last known good
        prev = j["previous_release"]
        target = prev && prev != @layout.current_release_id && File.directory?(@layout.release_path(prev)) ? prev : nil
        target ||= @activator.last_known_good&.dig("release_id") || prev
        ok, why = target ? @activator.compatible?(target) : [false, "no last known good release"]
        unless ok && target != @layout.current_release_id
          @journal.finalize!(outcome: "failed", detail: "#{detail}. Automatic rollback impossible (#{why}): administrator intervention required " \
                                                         "(backup #{j['backup'] || 'none'})")
          release_held_lock
          restart_now!("the previous content could not be restored in-process") if restart
          return "failed"
        end
        request_activation("rollback", release_id: target, deployment: j["id"], reason: detail) do |res|
          if res["ok"] && restart
            @journal.finalize!(outcome: "rolled_back", detail: "Automatic rollback to #{target} after failed verification; restarting (content registries)")
            release_held_lock
            restart_now!("rolled back to #{target}; the content registries must be rebuilt")
          elsif res["ok"] && !j["live"] && @engine.copyover&.available?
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
            restart_now!("the previous content could not be restored in-process") if restart
          end
        end
        "rolling_back"
      end

      # A controlled restart: everything is saved; the supervisor starts the
      # server again (without one, an administrator must), and the pre-boot
      # recovery has already put the content files and pins back.
      def restart_now!(why)
        Log.error("DEPLOYMENT controlled restart: #{why}")
        @engine.alert_staff("{bred}The server restarts: #{ANSI.escape(why)}{x}")
        @engine.request_shutdown("deployment recovery: #{why}", delay: 3, exit_status: EXIT_RESTART)
      end

      # An in-flight deployment found at boot that this process isn't the
      # new release of: the activation or the copyover was interrupted.
      # A deployment whose verification passed and was recorded
      # as last known good, but whose finalization was interrupted (a crash
      # between the commit point and the journal): finished, as healthy.
      def finish_confirmed!(j)
        if activation_mode == "supervisor" && !supervisor_finished?(j["id"])
          # the supervisor is still finishing it: wait, as a running
          # server would, rather than finalize ahead of it
          @journal.transition!("confirming", detail: "Confirmed as last known good; waiting for the supervisor to finish") unless j["state"] == "confirming"
          wait_for_supervisor!(j, j["health"] || {})
          return "confirming"
        end
        committed = ContentState.read(@layout)&.dig("id") == j["id"] && ContentState.commit!(@layout, keep: undo_keep)
        @journal.finalize!(outcome: "healthy", detail: "Verification had passed and #{j.dig('target', 'release_id') || 'the update'} was recorded as " \
                                                       "last known good; its finalization was interrupted and was completed at start" \
                                                       "#{committed ? ' (content transaction committed)' : ''}")
        reset_attempts!
        Log.warn("DEPLOYMENT #{j['id']}: finalization completed at start (it had been confirmed as last known good)")
        release_held_lock
        "healthy"
      end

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
        outcome = cur == j["previous_release"] || (j["live"] && cur != target) ? "rolled_back" : "failed"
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
          "max_attempts" => @config["deployment.max_attempts"] || 3,
          "previous_release" => @activator.pointer["previous"],
          "migration" => Migration.current(@layout),
          "expansions" => expansion_status(staged_id),
          "content_transaction" => ContentState.read(@layout)&.except("pins"),
          "content_digests" => @content_digests,
          "backup_verification" => @journal.current&.dig("backup_verification") || last_history_value("backup_verification"),
          "snapshot" => staged_id && pipeline.validation_for(staged_id)&.dig("snapshot"),
          "isolation" => @validator.isolation,
          "heartbeat" => heartbeat_status,
          "watchdog" => supervisor_state&.dig("watchdog"),
          "supervisor" => supervisor_state&.slice("failures", "deployment", "updated_at", "child"),
          "intervention" => supervisor_state&.dig("intervention"),
          "pending_recovery" => pending_recovery,
          "consistency" => consistency
        }
      end

      def heartbeat_status
        st = File.stat(@layout.heartbeat_path)
        doc = JSON.parse(File.read(@layout.heartbeat_path))
        doc.slice("pid", "boot_id", "release_id", "deployment", "state", "health", "lag").merge("age" => (Time.now - st.mtime).round(1))
      rescue StandardError
        nil
      end

      def supervisor_state
        doc = JSON.parse(File.read(@layout.supervisor_state_path))
        doc.is_a?(Hash) ? doc : nil
      rescue StandardError
        nil
      end

      # World expansions: what the running packs bring that the
      # world hasn't applied, and what the staged release's validation found.
      def expansion_status(staged_id)
        packs = Array(@config["game.content_packs"]).map(&:to_s).filter_map do |n|
          d = File.join(@config.path_for("game.content_dir").to_s, n)
          [n, d] if File.directory?(d)
        end.to_h
        { "pending_in_world" => World::SeedExpansion.new(store: @engine.store, packs: packs).pending,
          "staged" => staged_id && pipeline.validation_for(staged_id)&.dig("expansion")&.except("report") }
      rescue StandardError => e
        { "error" => e.message }
      end

      # What still needs finishing or deciding after an interruption.
      def pending_recovery
        out = []
        j = @journal.current
        out << "deployment #{j['id']} is #{j['state']}" if j && IN_FLIGHT.include?(j["state"])
        ct = ContentState.read(@layout)
        out << "content transaction #{ct['id']} is #{ct['state']}#{ct['held'] ? ' (held for an administrator)' : ''}" if ct
        mig = Migration.current(@layout)
        out << "migration #{mig['id']} is #{mig['state']}" if Migration.incomplete?(mig)
        p = @activator.pointer
        out << "activation pointer is #{p['state']} (#{p['deployment']})" if %w[activating rolling_back].include?(p["state"])
        n = Dir.glob(File.join(@layout.requests_dir, "req-*.json")).size
        out << "#{n} activation request(s) waiting for the supervisor" if n.positive?
        out
      rescue StandardError => e
        ["status unavailable: #{e.message}"]
      end

      # Does what runs match what is current? (code, content)
      def consistency
        running = @layout.running_release_id
        cur = @layout.current_release_id
        j = @journal.current
        notes = []
        if running && cur && running != cur && !(j && IN_FLIGHT.include?(j["state"]))
          notes << "running #{running} but current is #{cur} (a restart or copyover runs #{cur})"
        end
        { "ok" => notes.empty?, "notes" => notes }
      end

      def last_history_value(key)
        @journal.history(limit: 5).find { |e| e[key] }&.dig(key)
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
        when %w[fetch done]
          gone = Array(r.dig("classification", "pack_changes", "configured_removed"))
          "Staged release #{r['release_id']} (#{r.dig('classification', 'category')}, tree #{r['digest'].to_s[0, 12]})." \
            "#{gone.empty? ? '' : " It lacks #{gone.join(', ')}, which this server runs, so it can't be applied here: add your own packs to the release first."}"
        when %w[validate done]
          "Validation of #{r['release_id']}: #{r['ok'] ? 'PASSED' : "FAILED (#{Array(r['errors']).first(3).join('; ')})"}."
        else
          # (1.0.29: any other kind that ended well, such as the preparation
          # of an update, was reported as failed)
          op["state"] == "done" ? "Deployment #{op['kind']} finished." : "Deployment #{op['kind']} (#{op['id']}) failed: #{op['error']}"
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

      # The real path of a local source, which must lie in an approved
      # directory: a name is looked for in each; a path must be inside one,
      # after every link on the way is followed.
      def local_source!(src)
        raise ValidationError, "name a file or directory" if src.to_s.strip.empty? || src.to_s.include?("\0")

        roots = local_source_dirs.filter_map { |d| File.directory?(d) ? File.realpath(d) : nil }
        inside = ->(p) { roots.any? { |r| p.start_with?("#{r}/") } }
        tried = roots.map { |r| File.expand_path(src.to_s, r) }.uniq
        lexical = tried.select { |p| inside.(p) || local_source_dirs.any? { |d| p.start_with?("#{File.expand_path(d)}/") } }
        raise ValidationError, "local sources must be placed in #{local_source_dirs.join(' or ')}" if lexical.empty?

        path = lexical.find { |p| File.exist?(p) || File.symlink?(p) } or
          raise ValidationError, "no such file in #{local_source_dirs.join(' or ')}: #{File.basename(src.to_s)}"
        raise ValidationError, "#{File.basename(path)} is a link: name the release itself" if File.symlink?(path)

        real = File.realpath(path)
        raise ValidationError, "local sources must be placed in #{local_source_dirs.join(' or ')}" unless inside.(real)

        real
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
        @journal.transition!("preparing", detail: "Preparing #{meta['release_id']} (#{val['digest'][0, 12]}) in the background")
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
      # process adopts it and lets it go when verification ends. (1.0.29) As
      # a File: an IO has no flock, so the lock was only closed, never
      # unlocked, and the helper processes started before this (which carry
      # the same descriptor) kept it: "another deployment is already in
      # progress" until the next copyover.
      def adopt_lock_from_copyover
        fd = @engine.copyover_report&.dig("deployment", "lock_fd")
        return unless fd

        @held_lock = File.for_fd(fd.to_i, "r+", autoclose: true)
        @held_lock.close_on_exec = true
      rescue ArgumentError, SystemCallError
        @held_lock = nil
      end

      def automatic?(by) = by.to_s.start_with?("auto", "scheduled:auto")

      # CI is enforced wherever it is required: a missing, failed,
      # unavailable or mismatched CI record is never a pass. Automatic
      # deployments (including their scheduled apply) need it unless
      # deployment.ci.require_for_automatic is false; manual ones when
      # deployment.ci.require_for_manual is on.
      def ci_gate!(meta, by)
        need = automatic?(by) ? @config["deployment.ci.require_for_automatic"] != false : @config["deployment.ci.require_for_manual"] == true
        return unless need

        id = meta["release_id"]
        ci = meta["ci"]
        why = if ci.nil?
                if meta["source"] == "local" || meta["commit"].to_s.empty? then "it has no commit to check (local source)"
                elsif @config["deployment.ci.check"] == false then "CI checking is off (deployment.ci.check: false)"
                else "no CI status was recorded"
                end
              elsif ci["commit"].to_s != meta["commit"].to_s then "the CI status recorded is for another commit"
              elsif !ci["ok"] then ci["detail"].to_s
              end
        return unless why

        setting = automatic?(by) ? "deployment.ci.require_for_automatic" : "deployment.ci.require_for_manual"
        raise ValidationError, "CI has not passed for #{id}: #{why}. #{setting} is on; fetch it again once its checks pass"
      end

      # A validation counts only if it ran under the isolation the
      # policy requires now: a candidate validated unisolated (or before
      # "required" was set) is validated again, never deployed.
      def isolation_gate!(id, val)
        return unless (@config["deployment.validation.isolation"] || "automatic").to_s == "required"

        iso = val["isolation"] || {}
        deny = @config["deployment.validation.network"].to_s != "allow"
        ok = iso["policy"] == "required" && iso["ok"] && iso["jail"] && (!deny || iso["network_denied"])
        return if ok

        raise ValidationError, "#{id} was not validated under the required candidate isolation " \
                               "(#{iso['level'] || 'unknown'}, policy #{iso['policy'] || 'unknown'}): validate it again"
      end

      # The validated release an apply or a schedule is for: validation
      # passed, the approval (if given) names exactly its digest, the staged
      # record still names that digest, and production hasn't changed since
      # the validation (schema, configuration, pins, packs). The staged tree
      # itself is hashed again by the background preparation.
      def approved_release!(release_id, approval, by: nil)
        meta = pipeline.staged_meta!(release_id)
        id = meta["release_id"]
        val = pipeline.validation_for(id)
        raise ValidationError, "release #{id} has not been validated (update validate #{id})" unless val
        raise ValidationError, "release #{id} failed validation: #{Array(val['errors']).join('; ')}" unless val["ok"]

        digest = val["digest"]
        if approval && approval != digest
          raise ValidationError, "the approval was given for #{approval.to_s[0, 12]}, but #{id} is #{digest.to_s[0, 12]}: review it again"
        end
        raise ValidationError, "staged release #{id} changed after it was validated; fetch and validate it again" unless meta["digest"] == digest
        ci_gate!(meta, by)
        isolation_gate!(id, val)

        if (was = val["production"])
          now = fingerprint
          diff = now.keys.select { |k| was.key?(k) && was[k] != now[k] }
          unless diff.empty?
            raise ValidationError, "production changed since #{id} was validated (#{diff.join(', ')}): validate it again"
          end
        end
        [meta, val]
      end

      def fingerprint = Validator.fingerprint(@config, @layout)

      # World expansions the release's packs bring that the
      # production world hasn't applied (read from the manifests and the
      # world's ledger now, not trusted from the validation).
      def pending_expansions(meta)
        root = @layout.staged_path(meta["release_id"])
        ledger = @engine.store.read_json(World::SeedExpansion::APPLIED_FILE) || {}
        prod = @config.path_for("game.content_dir").to_s
        Array(@config["game.content_packs"]).map(&:to_s).flat_map do |n|
          dir = [File.join(root, "content", n), File.join(prod, n)].find { |d| File.directory?(d) } or next []
          World::SeedExpansion.manifests(dir).map { |m| "#{n}:#{m['name']}" }
        end.reject { |k| World::SeedExpansion.applied?(ledger[k]) }
      rescue ContentError, JSON::ParserError => e
        raise ValidationError, "the release's world expansion manifests can't be read: #{e.message}"
      end

      # Pending expansions need: the validation to have previewed exactly
      # them (on a copy of this world), the administrator's explicit
      # approval, and maintenance (never a hot reboot). Returns them.
      def expansion_gate!(meta, val, approve_expansion:, hotboot:)
        exp = pending_expansions(meta)
        return [] if exp.empty?

        seen = Array(val.dig("expansion", "pending")).sort
        unless seen == exp.sort && val.dig("expansion", "ok")
          raise ValidationError, "the world expansion#{exp.size == 1 ? '' : 's'} #{exp.join(', ')} #{exp.size == 1 ? 'was' : 'were'} not " \
                                 "previewed by #{meta['release_id']}'s validation against this world: validate it again"
        end
        added = Hash(val.dig("expansion", "added")).sort.map { |k, v| "#{v} #{k}" }.join(", ")
        unless approve_expansion
          raise ValidationError, "World expansion #{exp.join(', ')} (adds #{added}; #{val.dig('expansion', 'depending_additions')} " \
                                 "additions depend on others; no conflicts) changes the world and requires explicit approval " \
                                 "(--approve-expansion). It is applied in maintenance after a verified backup."
        end
        raise ValidationError, "a release with a world expansion can't be hot-booted: it runs only through maintenance (update apply --approve-expansion)" if hotboot

        exp
      end

      # The release a deployment replaced (its journal entry), recorded
      # with its content transaction so a later rollback can trace it.
      def deployment_previous_release(dep)
        j = @journal.current
        j && j["id"] == dep ? j["previous_release"] : nil
      end

      def undo_keep = (@config["deployment.release_retention"] || ContentState::UNDO_KEEP).to_i.clamp(2, 50)

      def content_transaction(meta, val, approve_pins:, deployment:, pins: nil, root: nil, old_root: nil, prepared: nil)
        Content::Transaction.new(@engine, new_root: root || @layout.staged_path(meta["release_id"]),
                                          changes: meta.dig("classification", "pack_changes"),
                                          old_root: old_root || @layout.current_release_path, approve_pins: approve_pins,
                                          deployment: deployment, release_id: meta["release_id"], digest: val["digest"], pins: pins,
                                          prepared: prepared, previous_release: deployment_previous_release(deployment))
      end

      # A consistent snapshot of the data, taken on the writer thread after
      # every queued save (Snapshot.capture!). cb.(record, error) on the loop.
      def capture_snapshot(label, &cb)
        @layout.ensure_engine_directories!
        dest = File.join(@layout.snapshots_dir, "#{label}-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}")
        rec = nil
        work = -> { rec = Snapshot.capture!(@engine.store, @engine.data_dir, dest) }
        if @engine.writer&.alive?
          @engine.writer.enqueue(label: "deployment snapshot", callback: ->(err) { cb.(err ? nil : rec, err) }) { work.() }
        else
          begin
            work.()
            cb.(rec, nil)
          rescue StandardError => e
            cb.(nil, e)
          end
        end
        dest
      end

      # The background half of an apply (Preparation): optional verified
      # backup from a snapshot, the tree hashed again, the content prepared.
      # The block runs on the loop with the result; a failure fails the
      # deployment (nothing was changed). Returns the operation id.
      def prepare!(plan, backup:, &done)
        meta = plan[:meta]
        params = { "release_id" => meta["release_id"], "digest" => plan[:val]["digest"],
                   "content" => { "mode" => plan[:content_mode], "content_dir" => File.expand_path(@config.path_for("game.content_dir")),
                                  "packs" => plan[:packs] },
                   "backup_label" => "pre-deploy-#{plan[:dep][-6, 6]}" }
        on_done = lambda do |op|
          if op["state"] == "done"
            done.(op["result"])
          else
            prepare_failed(plan, "preparation failed: #{op['error']}")
          end
        end
        start_with_id = lambda do |snap, id|
          @operations.start("prepare", params.merge("snapshot" => snap), by: plan[:by], id: id, &on_done)
        rescue StandardError => e
          Snapshot.remove!(snap) if snap
          prepare_failed(plan, "preparation could not start: #{e.message}")
          nil
        end
        start = ->(snap) { start_with_id.(snap, nil) }
        return start.(nil)&.dig("id") unless backup

        @journal.transition!("backing_up", detail: "Saving, then a consistent snapshot for the verified pre-deployment backup")
        @engine.save_all!
        op = @operations.reserve!("prepare", by: plan[:by])
        capture_snapshot("pre-deploy") do |rec, err|
          @operations.unreserve!
          if err
            @operations.fail_reserved!(op, "snapshot failed: #{err.message}")
            prepare_failed(plan, "snapshot failed: #{err.message}")
          else
            start_with_id.(rec["path"], op["id"])
          end
        end
        op["id"]
      end

      def prepare_failed(plan, why)
        fail_deployment!(why)
        release_held_lock
        @engine.alert_staff("{bred}Deployment of #{plan[:meta]['release_id']} failed: #{ANSI.escape(why)}{x}")
        tell(plan[:by], "Deployment of #{plan[:meta]['release_id']} failed (nothing was changed): #{why}")
      end

      # Back on the loop after the preparation: final save, then activation.
      def prepared(plan, prep)
        j = @journal.current
        return unless j && j["id"] == plan[:dep]

        bk = prep["backup"]
        @journal.transition!("saving", detail: "Saving all world and character state#{bk ? "; backup #{bk['name']} verified" : ''}",
                                       extra: { "backup" => bk&.dig("name"), "backup_verification" => bk, "prepared" => prep.except("backup") })
        @notifications.announce("reconnect_required") if plan[:meta].dig("classification", "tls_reconnect_required") && !plan[:live]
        @notifications.announce("saving")
        @engine.save_all!
        @notifications.announce("applying")
        @journal.transition!("activating", detail: "Requesting activation of #{plan[:meta]['release_id']} (#{activation_mode})")
        restart = !plan[:live] && (plan[:skip_exec] || !@engine.copyover&.available?)
        request_activation("activate", release_id: plan[:meta]["release_id"], digest: plan[:val]["digest"], deployment: plan[:dep],
                                       extra: { "restart" => restart || nil }) do |res|
          activation_done(res, plan, prep)
        end
      rescue StandardError => e
        prepare_failed(plan, e.message)
      end

      # Sends an activation request to the supervisor and waits for its
      # answer without blocking the loop (in-process mode: carried out by a
      # background thread). The block runs on the loop with the response,
      # which always belongs to this request and deployment. When the wait
      # times out, the request is cancelled under its lock, so it can never
      # be carried out later; if the supervisor answered first, that answer
      # is used.
      def request_activation(kind, release_id:, deployment:, digest: nil, reason: nil, extra: {}, &cont)
        Faults.check!(:deployment_activation, kind: kind, release_id: release_id)
        if activation_mode == "in_process"
          req = { "kind" => kind, "release_id" => release_id, "digest" => digest, "deployment" => deployment, "reason" => reason }
          Security::Guard.privileged do
            Thread.new do
              res = begin
                @activator.handle(req)
              rescue StandardError => e
                { "ok" => false, "error" => e.message }
              end
              @engine.completions.push(->(r) { cont.call(r) }, res)
            end
          end
          return
        end
        timeout = (@config["deployment.request_timeout"] || REQUEST_TIMEOUT).to_f
        rid = Activator.write_request!(@layout, kind: kind, deployment: deployment, release_id: release_id, digest: digest, reason: reason,
                                                ttl: timeout, extra: extra)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        task = nil
        task = @engine.scheduler.every(0.1, name: "deployment activation #{rid}") do
          res = Activator.read_response(@layout, rid)
          if res.nil? && Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > timeout
            case Activator.cancel_request!(@layout, rid)
            when :cancelled then res = { "ok" => false, "error" => "the supervisor did not answer within #{timeout.round}s (request cancelled)" }
            when :answered then res = Activator.read_response(@layout, rid)
            end # (:busy: being handled now; its answer comes next tick)
          end
          next unless res

          task.cancel!
          if res["deployment"] && res["deployment"] != deployment
            res = { "ok" => false, "error" => "the supervisor's answer belongs to #{res['deployment']}, not #{deployment}" }
          end
          cont.call(res)
        end
      end

      def activation_done(res, plan, prep)
        meta = plan[:meta]
        id = meta["release_id"]
        unless res["ok"]
          fail_deployment!("activation refused: #{res['error']}")
          release_held_lock
          @engine.alert_staff("{bred}Deployment of #{id} failed: #{ANSI.escape(res['error'].to_s)}{x}")
          tell(plan[:by], "Deployment of #{id} failed (activation refused): #{res['error']}")
          return
        end
        @journal.transition!("activated", detail: "current -> #{id} (previous #{res['previous'] || 'none'})",
                                          extra: { "activated_at" => Time.now.utc.iso8601 })
        Log.audit("DEPLOYMENT ACTIVATE #{id} by #{plan[:by]}")
        @engine.events.publish(:deployment_activated, release_id: id, version: meta["version"], by: plan[:by])
        prev_root = res["previous"] && @layout.release_path(res["previous"])
        content = content_transaction(meta, plan[:val], approve_pins: plan[:approve_pins], deployment: plan[:dep], pins: prep["pins"],
                                                        root: @layout.release_path(id), old_root: prev_root, prepared: prep["prepared_packs"])
        if plan[:live]
          begin
            rep = content.apply!
            @journal.transition!("activated", detail: "Live content reload: #{Array(rep['reloaded']).join(', ')} (#{rep['mode']})", extra: { "content" => rep })
            tell(plan[:by], "Deployment #{plan[:dep]}: #{id} reloaded live (#{Array(rep['reloaded']).join(', ')}); verifying for #{@health.window_seconds}s.")
            start_verification!(@journal.current)
          rescue Content::Transaction::RestartRequired => e
            undo_activation!(e.message)
            restart_now!(e.message)
          rescue StandardError, ScriptError => e
            undo_activation!(e.message)
          end
          return
        end
        begin
          content.stage_files!
        rescue StandardError => e
          undo_activation!("content files and pins: #{e.message}")
          return
        end
        if plan[:skip_exec] || !@engine.copyover&.available?
          @journal.transition!("activated", detail: "Release activated; it runs from the next restart (no copyover in this process)",
                                            extra: { "restart_pending" => true })
          tell(plan[:by], "Deployment #{plan[:dep]}: #{id} is activated and runs from the next restart (it is verified then).")
          release_held_lock
          return
        end
        @journal.transition!("copyover", detail: "Executing copyover into #{@layout.executable_for(id)}")
        copyover_into(id, plan[:dep])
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
        undo_activation!("copyover failed: #{e.message}") if dep
        raise unless dep
      end

      # Puts back what an activation changed (content files and pins, then
      # the link), then marks the deployment failed. Never touches player
      # data.
      def undo_activation!(why)
        dep = @journal.current&.dig("id")
        by = @journal.current&.dig("by")
        @journal.transition!("rolling_back", detail: "Undoing the activation: #{why}") if dep
        ct_ok, ct = ContentState.revert!(@layout, reason: why)
        request_activation("restore", release_id: nil, deployment: dep, reason: why) do |res|
          detail = "#{why}; #{res['ok'] ? "current restored to #{res['release_id'] || 'the previous release'}" : "restore failed: #{res['error']}"}" \
                   "; content: #{ct}"
          fail_deployment!(detail)
          release_held_lock
          @engine.alert_staff("{bred}Deployment failed: #{ANSI.escape(detail)}{x}")
          tell(by, "Deployment #{dep} failed: #{detail}")
          restart_now!("content could not be restored (#{ct})") unless ct_ok
        end
      end

      # Old releases are removed by a background worker (never on the loop),
      # and never one that recovery might need.
      def prune_releases
        return unless activation_mode == "in_process"
        return if @operations.busy?

        @operations.start("cleanup", { "retention" => @config["deployment.release_retention"] || 5, "keep" => protected_releases }, by: "system")
      rescue StandardError => e
        Log.warn("release retention: #{e.message}")
      end

      def protected_releases
        j = @journal.current
        mig = Migration.current(@layout)
        ([j&.dig("previous_release"), j&.dig("target", "release_id"), @activator.last_known_good&.dig("release_id"),
          @activator.pointer["previous"], @activator.pointer["candidate"], ContentState.read(@layout)&.dig("release_id"),
          mig && Migration.incomplete?(mig) ? mig["release_id"] : nil, mig && Migration.incomplete?(mig) ? mig["previous_release"] : nil] +
         @layout.list_releases.select { |r| @activator.registry(r)&.dig("baseline") }).compact.uniq
      end

      # Webhooks and notifications never wait on the loop.
      def notify_async(payload)
        Security::Guard.privileged do
          Thread.new do
            @client.send_notification(payload)
          rescue StandardError => e
            Log.warn("deployment notification failed: #{ConfigHelpers.redact_text(e.message)}")
          end
        end
      end

      # Migrations: never hot. The durable state machine (Migration): here
      # pending -> preparing (announce, refuse new logins, countdown) ->
      # quiescing (everything saved, the request handed to the supervisor,
      # the server stops). The supervisor then backs up the final data
      # (verified), activates, migrates, validates and starts the release.
      def start_maintenance!(meta, val, by:, mode:, approve_pins: false, expansions: [])
        what = (meta.dig("classification", "category") == "migration" ? ["a migration"] : []) + (expansions.empty? ? [] : ["a world expansion"])
        what = ["a migration"] if what.empty?
        unless mode == "supervisor"
          raise ValidationError, "#{what.join(' and ')} needs maintenance under the deployment supervisor (bin/yamimud-supervisor). Without it: " \
                                 "stop the server, back up, activate the release and run its bin/yamimud --migrate and --expand-seeds --apply " \
                                 "before starting it."
        end
        raise Error, "a #{@operations.busy_kind} operation is running (#{@operations.busy_id}); wait for it or cancel it" if @operations.busy?

        content = content_transaction(meta, val, approve_pins: approve_pins, deployment: nil)
        problems = content.conflicts
        raise ValidationError, "deployment refused: #{problems.join('; ')}" unless problems.empty?

        lock = @layout.acquire_lock(what: "maintenance #{meta['release_id']} by #{by}")
        dep = begin_deployment!(meta, val, by: by, mode: mode, category: meta.dig("classification", "category") == "migration" ? "migration" : "expansion", live: false)
        mig = Migration.start!(@layout, id: dep, release_id: meta["release_id"], digest: val["digest"], from_schema: @activator.data_schema,
                                        to_schema: meta["schema"] || @activator.data_schema, by: by, previous_release: @layout.current_release_id,
                                        expansions: expansions)
        countdown = (@config["deployment.maintenance_countdown"] || 10).to_i.clamp(0, 3600)
        mig = Migration.transition!(@layout.engine_migration_path, mig, "preparing", "maintenance announced; new logins refused; #{countdown}s countdown")
        @held_lock = lock
        @engine.maintenance!("deployment #{dep}")
        @notifications.announce("maintenance", reason: "#{expansions.empty? ? 'data migration' : 'world update'} to #{meta['version'] || meta['release_id']}; the server restarts in #{countdown}s")
        Log.audit("DEPLOYMENT MAINTENANCE #{meta['release_id']} (#{val['digest'][0, 12]}) by #{by}")
        @engine.scheduler.after(countdown, name: "deployment maintenance #{dep}") do
          quiesce_for_migration!(meta, val, mig, dep, by, approve_pins)
        end
        { "ok" => true, "mode" => "maintenance", "release_id" => meta["release_id"], "deployment" => dep, "migration" => mig["state"] }
      rescue StandardError => e
        if dep
          Migration.transition!(@layout.engine_migration_path, mig, "failed", "refused before anything changed: #{e.message}") if mig
          fail_deployment!(e.message)
        end
        @held_lock = nil
        @layout.release_lock(lock) if lock
        @engine.maintenance!(nil)
        raise
      end

      def quiesce_for_migration!(meta, val, mig, dep, by, approve_pins)
        # the new release's packs and pins (durable; the supervisor puts
        # them back if the migration doesn't go ahead)
        content_transaction(meta, val, approve_pins: approve_pins, deployment: dep).stage_files!
        @engine.save_all!
        mig = Migration.transition!(@layout.engine_migration_path, mig, "quiescing", "saved; stopping for the offline migration")
        @journal.transition!("maintenance", detail: "Offline migration requested (the supervisor backs up, migrates, validates, starts)")
        Activator.write_request!(@layout, kind: "maintenance", deployment: dep, release_id: meta["release_id"], digest: val["digest"],
                                          reason: "migration #{mig['from_schema']} -> #{mig['to_schema']}#{Array(mig['expansions']).empty? ? '' : "; world expansion #{mig['expansions'].join(', ')}"}",
                                          ttl: (@config["deployment.maintenance_timeout"] || 1800).to_i + 600)
        @engine.request_shutdown("deployment maintenance (#{dep})", delay: 0)
      rescue StandardError => e
        Migration.transition!(@layout.engine_migration_path, mig, "failed", "stopped before the server shut down: #{e.message}")
        fail_deployment!("maintenance failed: #{e.message}")
        release_held_lock
        @engine.maintenance!(nil)
        tell(by, "Maintenance for #{meta['release_id']} failed before anything changed: #{e.message}")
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
          if @config["deployment.ci.require_for_automatic"] != false && !op.dig("result", "ci", "ok")
            msg = "Automatic deployment of #{op.dig('result', 'release_id')} withheld: CI has not passed (#{op.dig('result', 'ci', 'detail') || 'no CI status'})"
            Log.warn(msg)
            @journal.append_log("auto", msg)
            @engine.alert_staff("{byellow}[update] #{ANSI.escape(msg)}{x}")
            next
          end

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
