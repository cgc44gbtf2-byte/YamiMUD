# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Core GitHub-integrated live update and deployment service.
    #
    # Shared by both in-game `update` administrative commands and YamiMUD
    # Studio's `/api/deployment/*` endpoints so every action goes through the
    # exact same locking, validation, backup, audit logging, and safety rules.
    class System
      attr_reader :engine, :config, :layout, :journal, :notifications, :validator, :client
      attr_accessor :test_runner

      def initialize(engine, client: nil, test_runner: nil)
        @engine = engine
        @config = engine.config
        @layout = Layout.new(@config)
        @journal = Journal.new(@layout)
        @notifications = Notifications.new(engine)
        @validator = Validator.new(engine, @layout)
        @client = client || GitHubClient.new(@config, layout: @layout)
        @test_runner = test_runner
        @last_check = nil
        @staged = nil
        @validation = nil
        @diff_cache = nil
        @scheduled = nil
        @schedule_task = nil
        @check_task = nil
        @failed_attempts = 0
      end

      def enabled? = @config["deployment.enabled"] == true

      def require_enabled!
        raise ValidationError, "Deployment system is disabled (set deployment.enabled: true in config)." unless enabled?
      end

      # Called during Engine#boot! after listeners and world are up.
      def on_boot!
        return unless enabled?

        @layout.ensure_directories!
        verify_startup_health!
        start_background_checks!
      end

      def start_background_checks!
        return unless enabled? && @config["deployment.auto_check"]
        return if @check_task && !@check_task.cancelled?

        interval = (@config["deployment.check_interval"] || 3600).to_i.clamp(60, 86_400)
        @check_task = @engine.scheduler.every(interval, name: "deployment update check") do
          begin
            info = check(by: "scheduler")
            if info["update_available"] && @config["deployment.automatic_deploy"]
              attempt_automatic_deploy!(info)
            end
          rescue StandardError => e
            Log.warn("scheduled update check failed: #{ConfigHelpers.redact_text(e.message)}")
          end
        end
      end

      def stop!
        @schedule_task&.cancel!
        @schedule_task = nil
        @check_task&.cancel!
        @check_task = nil
      end

      # 1. Detect an available GitHub update.
      def check(by: "system", ref: nil)
        require_enabled!
        info = @client.latest_update(ref: ref)
        current_commit = current_commit_sha
        available = update_available?(info, current_commit)
        result = info.merge(
          "checked_at" => Time.now.utc.iso8601,
          "current_version" => YamiMUD::VERSION,
          "current_commit" => current_commit,
          "update_available" => available
        )
        @last_check = result
        @journal.append_log("check", "Update check by #{by}: #{available ? "update available (#{result['name']})" : "up to date"}")
        @notifications.announce("available", version: result["version"] || result["name"]) if available && by == "scheduler"
        @engine.events.publish(:deployment_checked, result: result, by: by)
        result
      end

      def versions(limit: 20)
        require_enabled!
        releases = @client.list_releases(limit: limit)
        releases.empty? ? @client.list_tags(limit: limit) : releases
      end

      def changes(ref: nil)
        require_enabled!
        info = if ref && !ref.to_s.empty?
                 @client.resolve_ref(ref)
               elsif @last_check
                 @last_check
               else
                 check(by: "changes")
               end
        out = {
          "name" => info["name"],
          "version" => info["version"],
          "commit" => info["commit"],
          "published_at" => info["published_at"],
          "notes" => info["notes"].to_s
        }
        cur = current_commit_sha
        if cur && info["commit"] && cur != info["commit"]
          begin
            cmp = @client.compare(cur, info["commit"])
            out["commits"] = cmp["commits"]
            out["files"] = cmp["files"]
            out["ahead_by"] = cmp["ahead_by"]
          rescue StandardError
            nil
          end
        end
        out
      end

      # 2 & 3. Retrieve the selected release or commit and stage in isolation.
      def fetch(ref: nil, by: "system", expected_sha256: nil, local_source: nil)
        require_enabled!
        @layout.with_lock(what: "fetch by #{by}") do
          @layout.ensure_directories!
          info = if local_source
                   build_local_meta(local_source, ref)
                 else
                   @client.latest_update(ref: ref)
                 end

          release_id = @layout.sanitize_release_id(
            info["tag"] || "#{info['version'] || 'commit'}-#{(info['commit'] || Time.now.to_i.to_s)[0, 8]}"
          )
          staged_dir = @layout.staged_path(release_id)
          FileUtils.rm_rf(staged_dir)

          artifact_info = if local_source
                            stage_local_source!(local_source, staged_dir)
                          else
                            tar_path = File.join(@layout.staging_dir, ".#{release_id}.tar.gz")
                            dl = @client.download_archive(url: info.fetch("tarball_url"), dest_path: tar_path,
                                                          expected_sha256: expected_sha256)
                            extracted = @client.extract_tarball!(tar_path, staged_dir)
                            FileUtils.rm_f(tar_path)
                            dl.merge("files" => extracted["files"])
                          end

          base_dir = @layout.current_release_path || YamiMUD::ROOT
          diff = Classifier.diff_directories(base_dir, staged_dir)
          cand_version = @validator.extract_constant(File.join(staged_dir, "lib/yamimud/version.rb"), /VERSION\s*=\s*"([^"]+)"/)
          cand_schema = @validator.extract_constant(File.join(staged_dir, "lib/yamimud/storage/migrator.rb"), /CURRENT\s*=\s*(\d+)/)&.to_i
          classification = Classifier.classify(
            files: diff["all"],
            current_version: YamiMUD::VERSION,
            target_version: cand_version || info["version"],
            current_schema: @validator.current_data_schema,
            target_schema: cand_schema,
            tls_front_active: @engine.respond_to?(:tls_front?) ? @engine.tls_front? : true,
            tls_enabled: @config["tls.enabled"] == true
          )

          @staged = info.merge(
            "release_id" => release_id,
            "staged_dir" => staged_dir,
            "version" => cand_version || info["version"],
            "schema" => cand_schema,
            "artifact_sha256" => artifact_info["sha256"],
            "expected_sha256" => expected_sha256,
            "files_extracted" => artifact_info["files"],
            "classification" => classification,
            "diff" => diff,
            "fetched_at" => Time.now.utc.iso8601,
            "fetched_by" => by
          )
          @diff_cache = diff
          @validation = nil
          @journal.append_log(release_id, "Staged release #{release_id} (#{classification['category']}) by #{by}")
          Log.audit("DEPLOYMENT FETCH #{release_id} by #{by}")
          @staged
        end
      end

      # 4, 5, 6, 7. Validate staged release without touching production data.
      def validate(release_id: nil, by: "system", run_tests: nil)
        require_enabled!
        meta = resolve_staged!(release_id)
        @layout.with_lock(what: "validate by #{by}") do
          res = @validator.validate(
            staged_dir: meta["staged_dir"],
            release_meta: meta,
            run_tests: run_tests,
            test_runner: @test_runner
          )
          @validation = res.merge("release_id" => meta["release_id"])
          @journal.append_log(meta["release_id"], "Validation #{res['ok'] ? 'PASSED' : 'FAILED'} by #{by}: #{res['errors'].join('; ')}")
          Log.audit("DEPLOYMENT VALIDATE #{meta['release_id']} ok=#{res['ok']} by #{by}")
          @validation
        end
      end

      def diff(release_id: nil)
        require_enabled!
        meta = resolve_staged!(release_id)
        {
          "release_id" => meta["release_id"],
          "classification" => meta["classification"],
          "added" => meta.dig("diff", "added") || [],
          "modified" => meta.dig("diff", "modified") || [],
          "removed" => meta.dig("diff", "removed") || []
        }
      end

      # 8–14. Activate an approved update (with backup, state save, optional
      # live content reload or copyover into the newly activated release).
      def apply(by: "system", release_id: nil, hotboot: false, approve_migration: false, skip_exec: false)
        require_enabled!
        check_attempt_limit!
        meta = resolve_staged!(release_id)
        classification = meta["classification"] || {}

        if classification["requires_approval"] && !approve_migration
          raise ValidationError, "Migration update (#{classification['reasons'].join(', ')}) requires explicit approval (pass --approve-migration)."
        end

        if @validation.nil? || @validation["release_id"] != meta["release_id"]
          validate(release_id: meta["release_id"], by: by)
        end
        unless @validation["ok"]
          raise ValidationError, "Staged release #{meta['release_id']} failed validation: #{@validation['errors'].join('; ')}"
        end

        if studio_publish_busy?
          raise Error, "Cannot deploy while a Studio draft publish is in progress; retry shortly."
        end

        @layout.with_lock(what: "apply #{meta['release_id']} by #{by}") do
          prev_release = @layout.current_release_id
          deploy_id = "dep-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
          @journal.start_transaction!(
            id: deploy_id,
            target: {
              "release_id" => meta["release_id"],
              "version" => meta["version"],
              "commit" => meta["commit"],
              "schema" => meta["schema"]
            },
            previous_release: prev_release,
            by: by,
            category: classification["category"]
          )

          # Step 8: Create verified production backup.
          backup_name = create_deployment_backup!(deploy_id)

          # Step 9: Notify connected players.
          if classification["tls_reconnect_required"]
            @notifications.announce("reconnect_required")
          end
          @notifications.announce("saving")

          # Step 10: Save all persistent game state.
          @journal.transition!("saving", detail: "Saving all world and character state", extra: { "backup" => backup_name })
          @engine.save_all!

          # Step 11: Promote staged release & atomically activate `current`.
          @notifications.announce("applying")
          @journal.transition!("activating", detail: "Promoting #{meta['release_id']} and activating current symlink")
          promoted_path = @layout.promote_staged!(meta["release_id"])
          @layout.activate!(meta["release_id"])
          @layout.prune_releases!(
            retention: @config["deployment.release_retention"] || 5,
            keep: [prev_release, @journal.last_known_good&.dig("release_id")]
          )
          Log.audit("DEPLOYMENT ACTIVATE #{meta['release_id']} (backup=#{backup_name}) by #{by}")
          @engine.events.publish(:deployment_activated, release_id: meta["release_id"], version: meta["version"], by: by)

          # Content-only update with live reload if requested and not forced hotboot.
          if !hotboot && classification["live_reload_eligible"] && @config["deployment.live_reload_content"] != false
            reloaded = reload_affected_packs!(promoted_path, classification["affected_packs"])
            @journal.record_last_known_good!(
              release_id: meta["release_id"], version: meta["version"] || YamiMUD::VERSION,
              commit: meta["commit"], schema: meta["schema"] || Migrator::CURRENT, path: promoted_path
            )
            @journal.finalize!(outcome: "completed", detail: "Live content reload completed (#{reloaded.join(', ')})")
            @notifications.announce("complete", version: meta["version"] || YamiMUD::VERSION)
            @client.send_notification({ "event" => "deployment_completed", "release_id" => meta["release_id"],
                                        "mode" => "live_reload", "by" => by })
            @staged = nil
            @failed_attempts = 0
            return { "ok" => true, "mode" => "live_reload", "release_id" => meta["release_id"],
                     "backup" => backup_name, "reloaded_packs" => reloaded }
          end

          # Step 12: Controlled copyover into the newly activated release.
          target_bin = @layout.executable_for(meta["release_id"])
          @journal.transition!("copyover", detail: "Executing copyover into #{target_bin}")
          @staged = nil

          if skip_exec || !@engine.copyover&.available?
            @journal.record_last_known_good!(
              release_id: meta["release_id"], version: meta["version"] || YamiMUD::VERSION,
              commit: meta["commit"], schema: meta["schema"] || Migrator::CURRENT, path: promoted_path
            )
            @journal.finalize!(outcome: "completed", detail: "Release activated (restart required for non-launcher process)")
            @failed_attempts = 0
            return { "ok" => true, "mode" => "staged_restart_required", "release_id" => meta["release_id"],
                     "backup" => backup_name, "executable" => target_bin }
          end

          new_cmd = build_target_restart_command(target_bin)
          @engine.copyover.perform!(
            by: "deployment:#{by}",
            command: new_cmd,
            deployment: {
              "id" => deploy_id,
              "release_id" => meta["release_id"],
              "version" => meta["version"],
              "previous_release" => prev_release,
              "backup" => backup_name
            }
          )
          { "ok" => true, "mode" => "copyover", "release_id" => meta["release_id"], "backup" => backup_name }
        rescue StandardError => e
          @failed_attempts += 1
          @journal.finalize!(outcome: "failed", detail: e.message) if @journal.current
          raise
        end
      end

      def hotboot(by: "system", release_id: nil, approve_migration: false)
        apply(by: by, release_id: release_id, hotboot: true, approve_migration: approve_migration)
      end

      def schedule(delay_seconds:, by: "system", release_id: nil, hotboot: true, approve_migration: false)
        require_enabled!
        delay = Integer(delay_seconds, exception: false)
        raise ValidationError, "schedule delay must be a non-negative integer (seconds)" unless delay && delay >= 0

        cancel(by: by, silent: true) if @scheduled
        meta = resolve_staged!(release_id)
        at = Time.now + delay
        @scheduled = {
          "release_id" => meta["release_id"],
          "scheduled_by" => by,
          "scheduled_at" => Time.now.utc.iso8601,
          "execute_at" => at.utc.iso8601,
          "remaining" => delay,
          "hotboot" => hotboot,
          "approve_migration" => approve_migration
        }
        @notifications.announce("scheduled", remaining: @notifications.human_duration(delay))
        Log.audit("DEPLOYMENT SCHEDULE #{meta['release_id']} in #{delay}s by #{by}")

        remaining = delay
        @schedule_task = @engine.scheduler.every(1, name: "deployment countdown") do
          remaining -= 1
          @scheduled["remaining"] = remaining if @scheduled
          if Notifications::COUNTDOWN_MARKS.include?(remaining)
            @notifications.announce("countdown", remaining: @notifications.human_duration(remaining))
          end
          if remaining <= 0
            task = @schedule_task
            @schedule_task = nil
            spec = @scheduled
            @scheduled = nil
            task&.cancel!
            begin
              apply(by: "scheduled:#{spec['scheduled_by']}", release_id: spec["release_id"],
                    hotboot: spec["hotboot"], approve_migration: spec["approve_migration"])
            rescue StandardError => e
              Log.exception(e, "scheduled deployment")
              @engine.alert_staff("{bred}Scheduled deployment failed: #{ANSI.escape(e.message)}{x}")
            end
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

      # Compatible engine rollback without automatically reverting player
      # progression or downgrading across an incompatible schema migration.
      def rollback(target_release_id: nil, by: "system", hotboot: false, confirm_data_loss: false, skip_exec: false)
        require_enabled!
        @layout.with_lock(what: "rollback by #{by}") do
          lkg = @journal.last_known_good
          current_id = @layout.current_release_id
          target_id = target_release_id ||
                      (lkg && lkg["release_id"] != current_id ? lkg["release_id"] : nil) ||
                      (@layout.list_releases - [current_id]).first
          raise ValidationError, "no previous release available to roll back to" unless target_id

          target_path = @layout.release_path(target_id)
          raise ValidationError, "rollback target release does not exist: #{target_id}" unless File.directory?(target_path)

          target_schema = @validator.extract_constant(File.join(target_path, "lib/yamimud/storage/migrator.rb"), /CURRENT\s*=\s*(\d+)/)&.to_i
          running_schema = @validator.current_data_schema
          if target_schema && target_schema < running_schema
            unless confirm_data_loss
              raise ValidationError,
                    "Rollback to #{target_id} (schema #{target_schema}) is incompatible with current data schema #{running_schema}. " \
                    "Never automatically downgrading data; pass --confirm-data-loss and restore a matching backup offline if intended."
            end
          end

          deploy_id = "rb-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
          @journal.start_transaction!(
            id: deploy_id,
            target: { "release_id" => target_id, "schema" => target_schema },
            previous_release: current_id,
            by: by,
            category: "rollback"
          )
          @engine.save_all!
          @layout.activate!(target_id)
          @notifications.announce("rollback", release: target_id)
          Log.audit("DEPLOYMENT ROLLBACK #{current_id} -> #{target_id} by #{by}")
          @journal.finalize!(outcome: "rolled_back", detail: "Rolled back from #{current_id || 'unknown'} to #{target_id}")
          @engine.events.publish(:deployment_rolled_back, from: current_id, to: target_id, by: by)

          if hotboot && !skip_exec && @engine.copyover&.available?
            target_bin = @layout.executable_for(target_id)
            @engine.copyover.perform!(by: "rollback:#{by}", command: build_target_restart_command(target_bin))
          end

          { "ok" => true, "from" => current_id, "to" => target_id, "path" => target_path }
        end
      end

      # Called on boot to finalize a copyover deployment or recover from an
      # interrupted/crashed deployment.
      def verify_startup_health!
        j = @journal.current
        return nil unless j && Journal::IN_FLIGHT_STATES.include?(j["state"])

        target_id = j.dig("target", "release_id")
        current_id = @layout.current_release_id
        healthy = @engine.server && @engine.world && @engine.store &&
                  (current_id.nil? || current_id == target_id)

        if healthy
          version = j.dig("target", "version") || YamiMUD::VERSION
          @journal.record_last_known_good!(
            release_id: target_id || current_id || YamiMUD::VERSION,
            version: version,
            commit: j.dig("target", "commit"),
            schema: j.dig("target", "schema") || Migrator::CURRENT,
            path: @layout.current_release_path || YamiMUD::ROOT
          )
          @journal.finalize!(outcome: "completed", detail: "Startup health verification passed on YamiMUD #{YamiMUD::VERSION}")
          @notifications.announce("complete", version: version)
          @client.send_notification({ "event" => "deployment_completed", "release_id" => target_id, "version" => version })
          Log.info("DEPLOYMENT verified healthy: #{target_id} (YamiMUD #{YamiMUD::VERSION})")
          "completed"
        else
          recover_interrupted!
        end
      end

      # Reverts `current` to `last_known_good` if an in-flight deployment
      # crashed before health verification. Never reverts player data.
      def recover_interrupted!
        j = @journal.current
        return nil unless j && Journal::IN_FLIGHT_STATES.include?(j["state"])

        lkg = @journal.last_known_good
        fallback = j["previous_release"] || lkg&.dig("release_id")
        if fallback && File.directory?(@layout.release_path(fallback))
          target_schema = @validator.extract_constant(File.join(@layout.release_path(fallback), "lib/yamimud/storage/migrator.rb"), /CURRENT\s*=\s*(\d+)/)&.to_i
          if target_schema.nil? || target_schema >= @validator.current_data_schema
            @layout.activate!(fallback)
            @journal.finalize!(outcome: "rolled_back", detail: "Crash recovery restored current -> #{fallback}")
            Log.warn("DEPLOYMENT crash recovery restored release #{fallback}")
            return "rolled_back"
          end
        end
        @journal.finalize!(outcome: "failed", detail: "Interrupted deployment detected; manual review required")
        "failed"
      end

      def status
        {
          "enabled" => enabled?,
          "current_version" => YamiMUD::VERSION,
          "current_schema" => @validator.current_data_schema,
          "current_release" => @layout.current_release_id,
          "repository" => @config["deployment.repository"],
          "branch" => @config["deployment.branch"],
          "channel" => @config["deployment.channel"],
          "locked" => @layout.locked?,
          "connected_players" => @engine.sessions.size,
          "copyover_available" => @engine.copyover&.available? == true,
          "copyover_capabilities" => Engine::Copyover.audit_capabilities(@engine),
          "last_check" => @last_check,
          "staged" => @staged&.except("diff"),
          "validation" => @validation,
          "scheduled" => @scheduled,
          "journal" => @journal.current,
          "last_known_good" => @journal.last_known_good,
          "releases" => @layout.list_releases,
          "backups" => (@engine.backups&.list || []).last(10).reverse,
          "failed_attempts" => @failed_attempts,
          "max_attempts" => @config["deployment.max_attempts"] || 3
        }
      end

      def history(limit: 20) = @journal.history(limit: limit)
      def logs(deployment_id: nil, limit: 100) = @journal.read_logs(deployment_id: deployment_id, limit: limit)
      def config_view = ConfigHelpers.redacted_config(@config, layout: @layout)

      private

      def current_commit_sha
        @journal.last_known_good&.dig("commit")
      end

      def update_available?(info, current_commit)
        if info["version"] && !info["version"].to_s.empty?
          begin
            return Gem::Version.new(info["version"].to_s) > Gem::Version.new(YamiMUD::VERSION)
          rescue ArgumentError
            nil
          end
        end
        return info["commit"] != current_commit if current_commit && info["commit"]

        !info["commit"].to_s.empty?
      end

      def resolve_staged!(release_id = nil)
        return @staged if @staged && (release_id.nil? || @staged["release_id"] == release_id)

        id = release_id || @layout.list_staged.first
        raise ValidationError, "no staged release found (run 'update fetch' first)" unless id

        dir = @layout.staged_path(id)
        raise ValidationError, "staged release not found: #{id}" unless File.directory?(dir)

        base_dir = @layout.current_release_path || YamiMUD::ROOT
        diff = Classifier.diff_directories(base_dir, dir)
        cand_version = @validator.extract_constant(File.join(dir, "lib/yamimud/version.rb"), /VERSION\s*=\s*"([^"]+)"/)
        cand_schema = @validator.extract_constant(File.join(dir, "lib/yamimud/storage/migrator.rb"), /CURRENT\s*=\s*(\d+)/)&.to_i
        classification = Classifier.classify(
          files: diff["all"], current_version: YamiMUD::VERSION, target_version: cand_version,
          current_schema: @validator.current_data_schema, target_schema: cand_schema,
          tls_front_active: @engine.respond_to?(:tls_front?) ? @engine.tls_front? : true,
          tls_enabled: @config["tls.enabled"] == true
        )
        @staged = {
          "release_id" => id, "staged_dir" => dir, "version" => cand_version,
          "schema" => cand_schema, "classification" => classification, "diff" => diff
        }
      end

      def create_deployment_backup!(deploy_id)
        return nil if @config["deployment.require_backup"] == false

        @journal.transition!("backing_up", detail: "Creating verified pre-deployment backup")
        @engine.save_all!
        path = @engine.backups.snapshot!("pre-deploy-#{deploy_id[-6, 6]}")
        name = File.basename(path)
        fsck = @engine.backups.check(name)
        raise StorageError, "pre-deployment backup #{name} failed integrity check (#{fsck.errors} error(s))" unless fsck.ok?

        @journal.append_log(deploy_id, "Verified backup created: #{name}")
        name
      end

      def reload_affected_packs!(promoted_path, packs)
        reloaded = []
        content_dir = @config.path_for("game.content_dir")
        packs.each do |pack|
          next unless @engine.loader.loaded.key?(pack)

          src = File.join(promoted_path, "content", pack)
          dst = File.join(content_dir, pack)
          if File.directory?(src) && File.expand_path(src) != File.expand_path(dst)
            tmp = "#{dst}.updating-#{Process.pid}"
            FileUtils.rm_rf(tmp)
            FileUtils.cp_r(src, tmp)
            old = "#{dst}.prev-#{Process.pid}"
            FileUtils.rm_rf(old)
            File.rename(dst, old) if File.directory?(dst)
            File.rename(tmp, dst)
            begin
              @engine.loader.reload(pack)
              FileUtils.rm_rf(old)
            rescue StandardError
              FileUtils.rm_rf(dst)
              File.rename(old, dst) if File.directory?(old)
              raise
            end
          else
            @engine.loader.reload(pack)
          end
          reloaded << pack
        end
        reloaded
      end

      def build_target_restart_command(target_bin)
        cmd = Array(@engine.restart_command).dup
        return [RbConfig.ruby, target_bin] if cmd.empty?

        # Replace the script path argument (index 1, after ruby binary) with the
        # newly activated release's bin/yamimud so copyover NEVER re-execs the
        # old release path.
        cmd[1] = target_bin
        cmd
      end

      def studio_publish_busy?
        ws = @engine.respond_to?(:workspace) ? @engine.workspace : nil
        return false unless ws && ws.respond_to?(:busy?)

        ws.busy?
      rescue StandardError
        false
      end

      def check_attempt_limit!
        max = (@config["deployment.max_attempts"] || 3).to_i
        return if max <= 0 || @failed_attempts < max

        raise Error, "maximum deployment attempts (#{max}) reached; resolve the failure before retrying"
      end

      def attempt_automatic_deploy!(info)
        return unless in_maintenance_window?

        staged = fetch(ref: info["commit"] || info["ref"], by: "auto")
        return if staged.dig("classification", "requires_approval")

        res = validate(release_id: staged["release_id"], by: "auto")
        return unless res["ok"]

        countdown = (@config["deployment.countdown_seconds"] || 60).to_i
        schedule(delay_seconds: countdown, by: "auto", release_id: staged["release_id"], hotboot: true)
      end

      def in_maintenance_window?
        win = @config["deployment.maintenance_window"].to_s.strip
        return true if win.empty?

        m = win.match(/\A(\d{2}):(\d{2})-(\d{2}):(\d{2})\z/)
        return true unless m

        now = Time.now.utc
        cur = now.hour * 60 + now.min
        s = m[1].to_i * 60 + m[2].to_i
        e = m[3].to_i * 60 + m[4].to_i
        s <= e ? cur.between?(s, e) : (cur >= s || cur <= e)
      end

      def build_local_meta(local_source, ref)
        {
          "source" => "local",
          "channel" => @config["deployment.channel"] || "stable",
          "ref" => ref || File.basename(local_source.to_s),
          "tag" => ref,
          "version" => nil,
          "commit" => Digest::SHA256.hexdigest("#{local_source}:#{Time.now.to_f}"),
          "name" => ref || File.basename(local_source.to_s),
          "notes" => "Staged from local archive/directory"
        }
      end

      def stage_local_source!(local_source, staged_dir)
        if File.file?(local_source) && local_source.end_with?(".tar.gz", ".tgz")
          sha = Digest::SHA256.file(local_source).hexdigest
          extracted = @client.extract_tarball!(local_source, staged_dir)
          { "sha256" => sha, "files" => extracted["files"] }
        elsif File.directory?(local_source)
          FileUtils.cp_r(local_source, staged_dir)
          launcher = File.join(staged_dir, "bin", "yamimud")
          File.chmod(0o755, launcher) if File.file?(launcher)
          count = Dir.glob(File.join(staged_dir, "**", "*")).count { |f| File.file?(f) }
          { "sha256" => nil, "files" => count }
        else
          raise ValidationError, "local source not found: #{local_source}"
        end
      end
    end
  end
end
