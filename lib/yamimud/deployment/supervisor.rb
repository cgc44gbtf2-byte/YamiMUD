# frozen_string_literal: true

require "rbconfig"

module YamiMUD
  module Deployment
    # The deployment supervisor (bin/yamimud-supervisor): starts the server
    # from `current`, carries out its activation requests (it is not
    # sandboxed; the server may be), watches every launch, verifies each
    # deployment, and runs migrations offline.
    #
    # The watchdog, for every launch (not only deployments):
    #   - startup deadline: the server must report "running" within
    #     deployment.boot_timeout of being started;
    #   - first heartbeat: within deployment.watchdog.first_heartbeat_timeout
    #     (a server that hangs before its first heartbeat is caught);
    #   - freshness: a heartbeat is the server's only if it names the
    #     supervised pid, was written after that launch, and comes from a boot
    #     the supervisor hasn't seen die; a stale file (an earlier run, a dead
    #     boot) is ignored, never trusted; no fresh heartbeat for
    #     deployment.heartbeat_timeout = hung;
    #   - identity: the pid, the boot id (a copyover keeps the pid, changes
    #     the boot), the release it runs (only one it was started from or
    #     was asked to activate), the deployment it verifies;
    #   - responsiveness: the loop delay the server reports, beyond
    #     deployment.watchdog.max_loop_lag for deployment.watchdog.lag_grace
    #     seconds = unresponsive (alive, but not serving);
    #   - verification progress: a deployment's health report must keep
    #     moving (deployment.watchdog.verification_stall);
    #   - graceful shutdown: TERM, then KILL after deployment.shutdown_timeout.
    # A hung or unresponsive server is stopped and handled as a crash.
    #
    # Repeated failures: every failure and restart is counted on disk (they
    # survive supervisor restarts); max_attempts failures in a row (a run
    # healthy for deployment.watchdog.stable_after seconds resets the count)
    # or too many restarts in deployment.watchdog.restart_window stops the
    # supervisor for an administrator (exit 3) instead of looping.
    #
    # Deployments: every activation starts a verification window of its own;
    # the release becomes last known good only when the server reports its
    # checks passed for the whole window and the supervisor saw it alive
    # throughout. A crash, hang or failure during the window rolls back
    # (policy auto_on_crash, compatible schema only; content files and pins
    # put back first) or stops for an administrator.
    #
    # Supervisor restarts: the server it was supervising keeps running; a
    # new supervisor adopts it (same pid and start time) instead of starting
    # a second one. An interrupted migration is resumed (Migration) or stops
    # for an administrator.
    class Supervisor
      EXIT_INTERVENTION = 3

      attr_reader :state, :layout, :activator

      def initialize(config, argv: [], launcher_root: YamiMUD::ROOT, out: $stderr, poll: 0.2)
        @config = config
        @argv = argv
        @launcher_root = launcher_root
        @out = out
        @poll = poll
        @layout = Layout.new(config)
        config.managed_content = managed_content
        @activator = Activator.new(config, @layout)
        @journal = Journal.new(@layout)
        @stop = false
        @child = nil
        @adopted = false
        @state = load_state
        @dead_boots = []
      end

      def window = (@config["deployment.health_check_timeout"] || 15).to_i.clamp(2, 3600)
      def max_failures = (@config["deployment.max_attempts"] || 3).to_i.clamp(1, 20)
      def heartbeat_timeout = (@config["deployment.heartbeat_timeout"] || 30).to_f.clamp(3, 3600)
      def boot_timeout = (@config["deployment.boot_timeout"] || 120).to_f.clamp(5, 3600)
      def auto_rollback? = @config["deployment.rollback_policy"].to_s != "manual"
      def wd(key, default) = (@config["deployment.watchdog.#{key}"] || default).to_f
      def first_heartbeat_timeout = wd("first_heartbeat_timeout", 60).clamp(3, 3600)
      def max_loop_lag = wd("max_loop_lag", 10).clamp(0.5, 600)
      def lag_grace = wd("lag_grace", 30).clamp(1, 3600)
      def verification_stall = wd("verification_stall", 30).clamp(3, 3600)
      def stable_after = wd("stable_after", 300).clamp(5, 86_400)
      def restart_window = wd("restart_window", 600).clamp(10, 86_400)
      def max_restarts = wd("max_restarts", 10).to_i.clamp(2, 100)
      def shutdown_timeout = (@config["deployment.shutdown_timeout"] || 60).to_f.clamp(2, 3600)

      def log(msg)
        line = "[yamimud-supervisor] #{msg}"
        @out&.puts(line)
        @journal.append_log("supervisor", msg)
      rescue StandardError
        nil
      end

      # -- state ---------------------------------------------------------------

      def load_state
        doc = JSON.parse(File.read(@layout.supervisor_state_path))
        doc.is_a?(Hash) ? doc : {}
      rescue StandardError
        {}
      end

      def save_state!
        @state["updated_at"] = Time.now.utc.iso8601
        FileUtils.mkdir_p(File.dirname(@layout.supervisor_state_path), mode: 0o700)
        AtomicFile.write(@layout.supervisor_state_path, JSON.pretty_generate(@state), fsync: true)
      end

      # (pids: this supervisor and, after an adoption, the one that started
      # the server: the server knows its supervisor by that pid)
      def presence!
        AtomicFile.write(@layout.supervisor_presence_path,
                         JSON.generate({ "pid" => Process.pid, "pids" => [Process.pid, *@adopted_from].uniq, "child" => @child,
                                         "heartbeat_at" => Time.now.utc.iso8601 }))
      end

      def intervention!(reason, backup: nil)
        @state["intervention"] = { "reason" => reason, "backup" => backup, "at" => Time.now.utc.iso8601 }.compact
        save_state!
        log("ADMINISTRATOR INTERVENTION REQUIRED: #{reason}#{backup ? " (pre-deployment backup: #{backup})" : ''}")
        finalize_journal("failed", "Supervisor stopped: #{reason}")
      end

      def clear_intervention!
        @state.delete("intervention")
        @state["failures"] = 0
        @state["restarts"] = []
        mig = sup_migration
        if mig && mig["state"] == "intervention_required"
          # the administrator resolved it: recorded, never resumed
          Migration.transition!(@layout.supervisor_migration_path, mig, "failed", "cleared by an administrator (--clear-intervention)")
        end
        save_state!
      end

      def watchdog_note!(changes)
        @state["watchdog"] = (@state["watchdog"] || {}).merge(changes.transform_keys(&:to_s))
      end

      # -- the loop -------------------------------------------------------------

      def run(once: false)
        @layout.ensure_directories!
        if (iv = @state["intervention"])
          log("not starting: intervention required since #{iv['at']}: #{iv['reason']} (after fixing it: bin/yamimud-supervisor --clear-intervention)")
          return EXIT_INTERVENTION
        end
        trap_signals
        adopt_orphan
        if (dep = unfinished_completion)
          # (1.0.3) verified (last known good names it) but the supervisor
          # stopped before it finished: finish it (whether the server is
          # still running or not), never roll it back. (1.0.5) Decided by
          # the records (confirmed, not marked complete), not by the phase
          # saved part-way through.
          log("deployment #{dep['id']}: #{dep['release_id']} had been confirmed as last known good; finishing its completion")
          complete!(dep)
        end
        unless @child
          code = resume_migration
          return code if code.is_a?(Integer)

          # verifying when this supervisor (and its server) stopped, e.g. a
          # power loss: that is a failed verification, never a pass
          dep = @state["deployment"]
          if code != :resumed && dep && dep["phase"] == "activated" && !dep["restart"]
            log("deployment #{dep['id']}: #{dep['release_id']} was being verified when the supervisor stopped; handled as a failure")
            @state["deployment"] = dep.merge("phase" => "failed", "failed" => "interrupted during verification")
            @state["failures"] = @state["failures"].to_i + 1
            save_state!
            @journal.note_failure!(dep["release_id"], "interrupted during verification (supervisor and server stopped)")
            code = deployment_failed(dep, "interrupted during verification (supervisor and server stopped)")
            return code if code.is_a?(Integer)
          end

          if (r = @activator.recover!)
            log("recovered an interrupted activation: #{r.inspect}")
          end
          if @layout.current_release_id.nil? && @config["deployment.register_baseline"] != false && @config["deployment.enabled"]
            id = @activator.register_baseline!(root: @launcher_root)
            log("registered baseline release #{id}")
          end
        end
        loop do
          status = run_child
          return 0 if @stop
          return 0 if status == :stopped

          outcome = after_exit(status)
          return outcome if outcome.is_a?(Integer)
          return(exit_ok?(status) ? 0 : 1) if once

          sleep 1
        end
      ensure
        FileUtils.rm_f(@layout.supervisor_presence_path) if @layout
      end

      def exit_ok?(status) = status.respond_to?(:success?) ? status.success? : status == :clean

      def trap_signals
        %w[INT TERM].each do |sig|
          Signal.trap(sig) do
            @stop = true
            begin
              Process.kill("TERM", @child) if @child
            rescue Errno::ESRCH
              nil
            end
          end
        end
      end

      def launcher
        exe = @layout.executable_for
        File.file?(exe) ? exe : File.join(@launcher_root, "bin", "yamimud")
      end

      # The packs follow the release link (game.content_dir: auto).
      def managed_content = File.join(File.expand_path(@layout.current_link), "content")

      def child_env(extra = {})
        { "YAMIMUD_SUPERVISOR_PID" => Process.pid.to_s, Config::MANAGED_CONTENT_ENV => managed_content }.merge(extra)
      end

      def proc_starttime(pid)
        File.read("/proc/#{pid}/stat").split(") ", 2).last.split[19].to_i
      rescue StandardError
        nil
      end

      # A server a previous supervisor started and that is still running
      # (same pid, same start time) is adopted, never duplicated.
      def adopt_orphan
        rec = @state["child"]
        return unless rec && rec["pid"].to_i.positive?

        pid = rec["pid"].to_i
        if proc_starttime(pid) && proc_starttime(pid) == rec["starttime"]
          @child = pid
          @adopted = true
          @adopted_from = Array(rec["supervisors"])
          @child_started = mono # (a fresh grace period: its deadlines restart from the adoption)
          @spawned_at = Time.now.utc - 1 # (heartbeats written from now on count)
          @expected = Array(rec["releases"])
          log("adopted the running server pid #{pid} (started #{rec['started_at']}) from a previous supervisor")
        else
          @state.delete("child")
          save_state!
        end
      rescue ArgumentError
        @state.delete("child")
      end

      # Runs (or watches) the server until it exits; returns its status
      # (a Process::Status, or :clean / :crashed for an adopted one), or
      # :stopped when the supervisor itself is stopping.
      def run_child(env: {})
        @killed_for = nil
        @kill_at = nil
        presence!
        unless @child
          @child = Process.spawn(child_env(env), RbConfig.ruby, launcher, *@argv)
          @adopted = false
          @child_started = mono
          @spawned_at = Time.now.utc
          @expected = [@layout.current_release_id].compact
          log("started server pid #{@child} from #{File.dirname(File.dirname(launcher))}")
        end
        @adopted_from = [] unless @adopted
        @state["child"] = { "pid" => @child, "starttime" => proc_starttime(@child), "started_at" => @spawned_at.iso8601(3),
                            "releases" => @expected, "supervisors" => [Process.pid, *@adopted_from].uniq }
        watchdog_note!("child" => @child, "spawned_at" => @spawned_at.iso8601, "phase" => "starting", "boot_id" => nil)
        save_state!
        @last_beat = nil
        @first_beat_mono = nil
        @running_seen = false
        @lag_since = nil
        @stable_noted = false
        status = nil
        last_presence = 0.0
        stopping_at = nil
        until status
          sleep @poll
          if mono - last_presence >= 1
            presence!
            last_presence = mono
          end
          if @stop
            stopping_at ||= begin
              log("stopping: TERM sent to server pid #{@child} (KILL after #{shutdown_timeout.round}s)")
              mono
            end
            kill_now("KILL") if mono - stopping_at > shutdown_timeout
          else
            handle_requests
            watch
          end
          if @kill_at && mono > @kill_at
            kill_now("KILL")
            @kill_at = nil
          end
          status = child_status
        end
        @kill_at = nil
        @state.delete("child")
        save_state!
        @child = nil
        @stop ? :stopped : status
      end

      def kill_now(sig)
        Process.kill(sig, @child) if @child
      rescue Errno::ESRCH
        nil
      end

      def child_status
        unless @adopted
          _, st = Process.wait2(@child, Process::WNOHANG)
          return st
        end
        return nil if proc_starttime(@child) # (not our child: poll it)

        # an adopted server's exit status can't be read: a clean stop
        # removes the data directory's crash marker
        File.exist?(File.join(@config.path_for("storage.data_dir"), Engine::MARKER)) ? :crashed : :clean
      end

      def mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def handle_requests
        @activator.process_requests!(expect_pid: @child).each do |req, res|
          log("request #{req['kind']} #{req['release_id']} (#{req['deployment']}): #{res['ok'] ? 'done' : "refused: #{res['error']}"}")
          next unless res["ok"]

          case req["kind"]
          when "activate"
            @state["deployment"] = { "id" => req["deployment"], "release_id" => req["release_id"], "phase" => "activated",
                                     "activated_at" => Time.now.utc.iso8601, "previous" => res["previous"],
                                     "restart" => req["restart"] ? true : nil }.compact
            @deploy_started = mono
            @deploy_boot = nil
            @expected |= [req["release_id"]]
          when "rollback"
            @state["deployment"] = (@state["deployment"] || {}).merge("phase" => "rolled_back", "rolled_back_to" => res["release_id"])
            @deploy_started = nil
            @expected |= [res["release_id"]]
          when "restore"
            @state["deployment"] = (@state["deployment"] || {}).merge("phase" => "restored")
            @deploy_started = nil
            @expected |= [res["release_id"]].compact
          when "maintenance"
            @state["maintenance"] = req
          end
          @state["child"]["releases"] = @expected if @state["child"]
          save_state!
        end
      end

      # The heartbeat, if it is this launch's: the supervised pid, written
      # after the launch, from a boot not known dead. Anything else (a file
      # left by an earlier run, a dead boot) is stale and ignored.
      def heartbeat
        st = File.stat(@layout.heartbeat_path)
        doc = JSON.parse(File.read(@layout.heartbeat_path))
        return nil unless doc["pid"] == @child
        return nil if @spawned_at && st.mtime < @spawned_at - 1
        return nil if @dead_boots.include?(doc["boot_id"])

        doc.merge("age" => Time.now - st.mtime)
      rescue StandardError
        nil
      end

      # The watchdog, every tick.
      def watch
        @child_started ||= mono
        @expected ||= []
        hb = heartbeat
        since = mono - @child_started
        if hb && hb["age"] < 3
          @first_beat_mono ||= mono
          @last_beat = mono
          @boot_seen = mono if hb["state"] == "booting" && @last_boot_id != hb["boot_id"]
          @last_boot_id = hb["boot_id"]
          @last_state = hb["state"]
          if @state.dig("watchdog", "boot_id") != hb["boot_id"]
            watchdog_note!("boot_id" => hb["boot_id"], "release_id" => hb["release_id"], "first_heartbeat_after" => since.round(1))
            save_state!
          end
        end
        @running_seen ||= hb && hb["state"] == "running"
        if hb && !@running_seen.nil? && @running_seen && @state.dig("watchdog", "phase") == "starting"
          watchdog_note!("phase" => "running", "running_after" => since.round(1))
          save_state!
        end
        return kill_child("no heartbeat within #{first_heartbeat_timeout.round}s of starting (hung before its first heartbeat)") if @first_beat_mono.nil? && since > first_heartbeat_timeout
        return kill_child("not running #{boot_timeout.round}s after it was started (startup deadline)") if !@running_seen && since > boot_timeout
        if @last_beat && mono - @last_beat > heartbeat_timeout
          # a server still booting (first boot or a copyover's new image)
          # has until the startup deadline, counted from its boot
          booting = @last_state == "booting" && @boot_seen && mono - @boot_seen < boot_timeout
          return kill_child("no heartbeat for #{heartbeat_timeout.round}s (hung)") unless booting
          return kill_child("still booting #{boot_timeout.round}s after it began (startup deadline)") if mono - @boot_seen >= boot_timeout
        end
        if hb && hb["release_id"] && !@expected.empty? && !@expected.include?(hb["release_id"])
          return kill_child("running release #{hb['release_id']}, which it was neither started from nor asked to activate (#{@expected.join(', ')})")
        end
        if hb && hb["lag"].to_f > max_loop_lag
          @lag_since ||= mono
          return kill_child(format("game loop unresponsive (delay %.1fs) for %ds", hb["lag"].to_f, lag_grace)) if mono - @lag_since > lag_grace
        else
          @lag_since = nil
        end
        if !@stable_noted && @running_seen && since > stable_after && @state["failures"].to_i.positive? && !verifying?
          @stable_noted = true
          @state["failures"] = 0
          save_state!
          log("server stable for #{stable_after.round}s: failure count reset")
        end
        watch_deployment(hb)
      end

      def verifying? = @state.dig("deployment", "phase") == "activated"

      def watch_deployment(hb)
        dep = @state["deployment"]
        return unless dep && dep["phase"] == "activated"

        @deploy_started ||= mono # (supervisor restarted mid-window: the window starts again)
        # "runs from the next restart": nothing to watch until a boot of
        # the release reports (then the window starts as usual)
        return if dep["restart"] && !(hb && hb["release_id"] == dep["release_id"] && hb["deployment"] == dep["id"])

        if hb && hb["deployment"] == dep["id"] && (hb["release_id"] == dep["release_id"] || hb["live"])
          if @deploy_boot != hb["boot_id"]
            @deploy_boot = hb["boot_id"]
            @deploy_seen = mono
            @report_moved = mono
            @report_seen = nil
            log("deployment #{dep['id']}: #{dep['release_id']} booted (pid #{hb['pid']}, boot #{hb['boot_id']}); verifying for #{window}s")
          end
          report = Health.read_report(@layout, dep["id"])
          if report && report["boot_id"] == hb["boot_id"] && report["updated_at"] != @report_seen
            @report_seen = report["updated_at"]
            @report_moved = mono
          end
          if report && report["state"] == "healthy" && report["boot_id"] == hb["boot_id"] && mono - @deploy_seen >= window
            healthy!(dep, hb)
          elsif report && report["state"] == "failed"
            # the server rolls back itself (copyover into the previous
            # release); if it doesn't, the grace period ends it
            kill_child("verification failed and no rollback followed") if mono - @deploy_started > window + 60
          elsif report&.dig("state") == "verifying" && mono - @report_moved > verification_stall
            kill_child("verification stalled: no health report for #{verification_stall.round}s")
          end
        elsif mono - @deploy_started > boot_timeout
          kill_child("release #{dep['release_id']} did not report within #{boot_timeout.round}s of activation")
        end
      end

      def healthy!(dep, hb)
        id = hb["live"] ? dep["release_id"] : hb["release_id"] # (a live content update: the release whose content runs)
        reg = id && @activator.registry(id)
        # the commit point: from this write on the deployment is complete,
        # whatever is interrupted afterwards (complete! finishes the rest)
        @activator.record_last_known_good!(release_id: id, version: hb["version"], commit: reg&.dig("commit"),
                                           schema: hb["schema"], deployment: dep["id"])
        Faults.crash_point!("supervisor:confirmed")
        complete!(dep)
        log("deployment #{dep['id']}: #{id} healthy for #{window}s; recorded as last known good")
        prune
      end

      # The supervisor's deployment, if it was confirmed (last known good
      # names it: the commit point) and complete! didn't finish: not marked
      # complete (interrupted at any step, whatever phase it had saved), or
      # still "activated" (its own state never caught up).
      def unfinished_completion
        dep = @state["deployment"]
        return nil unless dep && %w[activated healthy].include?(dep["phase"]) && @activator.confirmed?(dep["id"])
        return nil if dep["phase"] == "healthy" && @activator.completed?(dep["id"])

        dep
      end

      # Everything after the commit point of a verified deployment:
      # idempotent, so a supervisor that stopped part-way finishes it
      # (unfinished_completion finds it by the completion mark, which is
      # written last).
      def complete!(dep)
        # only now is the content's rollback material no longer needed
        if ContentState.read(@layout)&.dig("id") == dep["id"]
          ContentState.commit!(@layout, keep: (@config["deployment.release_retention"] || ContentState::UNDO_KEEP).to_i.clamp(2, 50))
        end
        if (mig = sup_migration) && mig["id"] == dep["id"] && %w[starting verifying].include?(mig["state"])
          Migration.transition!(@layout.supervisor_migration_path, mig, "completed", "verified for #{window}s; last known good")
        end
        @state["deployment"] = dep.merge("phase" => "healthy", "healthy_at" => dep["healthy_at"] || Time.now.utc.iso8601)
        @state["failures"] = 0
        save_state!
        Faults.crash_point!("supervisor:completing")
        # last: the server finalizes its journal only after this
        @activator.mark_completed!(dep["id"])
        @deploy_started = nil
      end

      # Old releases go here, in the supervisor (never on the game loop),
      # keeping everything recovery could need.
      def prune
        keep = [@activator.last_known_good&.dig("release_id"), @activator.pointer["previous"], @activator.pointer["candidate"],
                ContentState.read(@layout)&.dig("release_id")]
        mig = Migration.current(@layout)
        keep += [mig["release_id"], mig["previous_release"]] if mig
        keep += @layout.list_releases.select { |r| @activator.registry(r)&.dig("baseline") }
        removed = @layout.prune_releases!(retention: @config["deployment.release_retention"] || 5, keep: keep.compact)
        log("retention removed #{removed.join(', ')}") unless removed.empty?
      rescue StandardError => e
        log("retention: #{e.message}")
      end

      # TERM now, KILL if it is still there 10 seconds later.
      def kill_child(why)
        return unless @child && !@killed_for

        log("stopping server pid #{@child}: #{why}")
        @killed_for = why
        hb_boot = @state.dig("watchdog", "boot_id")
        @dead_boots << hb_boot if hb_boot
        watchdog_note!("last_kill" => { "why" => why, "at" => Time.now.utc.iso8601, "pid" => @child })
        save_state!
        @kill_at = mono + 10
        kill_now("TERM")
        nil
      end

      def restarts_recent!
        now = Time.now.utc
        r = Array(@state["restarts"]).select { |t| now - Time.parse(t) < restart_window rescue false } # rubocop:disable Style/RescueModifier
        r << now.iso8601
        @state["restarts"] = r.last(100)
        r.size
      end

      # Decides what happens after the server exited. Returns an exit code
      # to stop the supervisor, or nil to start the server again.
      def after_exit(status)
        @dead_boots << @state.dig("watchdog", "boot_id") if @state.dig("watchdog", "boot_id")
        code = status.respond_to?(:exitstatus) ? status.exitstatus : nil
        if (req = @state.delete("maintenance")) || engine_migration_handoff
          save_state!
          return resume_migration(req)
        end
        if code == Recovery::EXIT_BLOCKED
          intervention!("the server refused to start (exit #{code}): an unfinished migration or content transaction needs an administrator; see its log")
          return EXIT_INTERVENTION
        end
        if exit_ok?(status) && !@killed_for
          log("server exited normally")
          return 0
        end
        restarts = restarts_recent!
        if code == System::EXIT_RESTART && !@killed_for
          save_state!
          if restarts > max_restarts
            intervention!("#{restarts} restarts within #{restart_window.round}s")
            return EXIT_INTERVENTION
          end
          log("server asked for a clean restart (deployment recovery); restarting")
          return nil
        end

        why = @killed_for || (status.respond_to?(:exitstatus) ? "exit #{status.exitstatus || "signal #{status.termsig}"}" : "stopped (#{status})")
        @killed_for = nil
        @state["failures"] = @state["failures"].to_i + 1
        cur = @layout.current_release_id
        (@state["by_release"] ||= {})[cur.to_s] = @state["by_release"][cur.to_s].to_i + 1
        watchdog_note!("last_exit" => { "why" => why, "at" => Time.now.utc.iso8601 })
        save_state!
        dep = @state["deployment"]
        if unfinished_completion
          # verified already (last known good): a crash afterwards is an
          # ordinary crash, never a reason to roll the deployment back
          log("deployment #{dep['id']}: #{dep['release_id']} was already confirmed; finishing its completion")
          complete!(dep)
          dep = @state["deployment"]
        end
        if dep && dep["phase"] == "activated"
          log("deployment #{dep['id']}: #{dep['release_id']} failed during verification (#{why})")
          @journal.note_failure!(dep["release_id"], "crashed during verification: #{why}")
          @state["deployment"] = dep.merge("phase" => "failed", "failed" => why)
          save_state!
          return deployment_failed(dep, why)
        end
        if @state["failures"].to_i >= max_failures
          intervention!("the server failed #{@state['failures']} times in a row (last: #{why})")
          return EXIT_INTERVENTION
        end
        if restarts > max_restarts
          intervention!("#{restarts} restarts within #{restart_window.round}s (last: #{why})")
          return EXIT_INTERVENTION
        end
        log("server failed (#{why}); restarting (#{@state['failures']}/#{max_failures})")
        nil
      end

      def deployment_failed(dep, why)
        if @activator.confirmed?(dep["id"])
          log("deployment #{dep['id']}: confirmed as last known good before it was reported failed (#{why}); kept")
          complete!(dep)
          return nil
        end
        backup = journal_backup(dep["id"])
        if (mig = sup_migration) && mig["id"] == dep["id"]
          # a migrated release that failed: its data can't go back
          Migration.transition!(@layout.supervisor_migration_path, mig, "intervention_required",
                                "the migrated release failed its verification (#{why}); the data is already migrated")
          intervention!("the migrated release #{dep['release_id']} failed (#{why}); the data can't be downgraded automatically",
                        backup: mig.dig("backup", "name"))
          return EXIT_INTERVENTION
        end
        unless auto_rollback?
          intervention!("release #{dep['release_id']} failed (#{why}); rollback policy is manual", backup: backup)
          return EXIT_INTERVENTION
        end
        ok_content, ct = content_revert(dep["id"], "release #{dep['release_id']} failed: #{why}")
        unless ok_content
          intervention!("release #{dep['release_id']} failed (#{why}) and its content couldn't be put back: #{ct}", backup: backup)
          return EXIT_INTERVENTION
        end
        res = begin
          @activator.rollback!(nil, deployment: dep["id"], reason: why) # (the release it replaced; Activator#rollback!)
        rescue Error => e
          { "ok" => false, "error" => e.message }
        end
        unless res["ok"]
          intervention!("release #{dep['release_id']} failed (#{why}) and can't be rolled back automatically: #{res['error']}", backup: backup)
          return EXIT_INTERVENTION
        end
        log("rolled back current -> #{res['release_id']} (data schema unchanged; content: #{ct})")
        finalize_journal("rolled_back", "Supervisor rolled back #{dep['release_id']} -> #{res['release_id']} after: #{why}")
        @state["deployment"] = dep.merge("phase" => "rolled_back", "rolled_back_to" => res["release_id"])
        save_state!
        if @state["failures"].to_i >= max_failures
          intervention!("#{@state['failures']} failures in a row", backup: backup)
          return EXIT_INTERVENTION
        end
        nil
      end

      # The content a failed deployment brought, put back (its own
      # transaction only).
      def content_revert(dep_id, reason)
        ct = ContentState.read(@layout)
        return [true, "no content transaction"] unless ct && ct["id"] == dep_id

        ContentState.revert!(@layout, reason: reason)
      end

      # -- migrations (Migration) --------------------------------------------

      def sup_migration = Migration.read(@layout.supervisor_migration_path)

      # The server stopped after handing a migration over (its record is
      # quiescing), whether or not the request file is still there.
      def engine_migration_handoff
        eng = Migration.read(@layout.engine_migration_path)
        sup = sup_migration
        eng && eng["state"] == "quiescing" && !(sup && sup["id"] == eng["id"])
      end

      # Starts or resumes a migration from its last durable state. Returns
      # an exit code (stop), or nil (start the server: the migrated release
      # or, when nothing changed, the previous one).
      def resume_migration(req = nil)
        sup = sup_migration
        eng = Migration.read(@layout.engine_migration_path)
        doc = if sup && Migration.incomplete?(sup) then sup
              elsif eng && eng["state"] == "quiescing" && !(sup && sup["id"] == eng["id"]) then eng
              end
        if doc.nil?
          log("maintenance request #{req['deployment']} without a quiescing migration record: ignored") if req
          return nil
        end
        if doc["state"] == "intervention_required"
          intervention!("migration #{doc['id']} needs an administrator: #{doc.dig('history', -1, 'detail')}", backup: doc.dig("backup", "name"))
          return EXIT_INTERVENTION
        end
        log("migration #{doc['id']} to #{doc['release_id']}: #{doc['state'] == 'quiescing' ? 'starting' : "resuming from #{doc['state']}"}")
        stop_orphan_step
        migrate!(doc)
      end

      def mig!(doc, state, detail = nil, extra = {})
        Migration.transition!(@layout.supervisor_migration_path, doc, state, detail, extra).tap do |d|
          log("migration #{d['id']}: #{state}#{detail ? " (#{detail})" : ''}")
        end
      end

      # The supervisor's side of the state machine. Each step is safe to
      # run again after an interruption.
      def migrate!(doc)
        id = doc["release_id"]
        loop do
          case doc["state"]
          when "quiescing", "backing_up"
            doc = mig!(doc, "backing_up", "verified backup of the final data (server stopped)")
            bk = begin
              final_backup(doc)
            rescue StandardError => e
              return migration_failed(doc, "the pre-migration backup failed: #{e.message}")
            end
            doc = mig!(doc, "activating", "backup #{bk['name']} verified", "backup" => bk)
          when "activating"
            return migration_failed(doc, "no verified pre-migration backup recorded") unless doc.dig("backup", "verified")

            begin
              @activator.activate!(id, digest: doc["digest"], deployment: doc["id"], allow_schema_change: true) unless activated?(doc)
            rescue Error, SystemCallError => e
              return migration_failed(doc, "activation refused: #{e.message}")
            end
            doc = if doc["from_schema"] == doc["to_schema"] && !Array(doc["expansions"]).empty?
                    mig!(doc, "expanding", "#{id} is current; applying the world expansion #{doc['expansions'].join(', ')} with its bin/yamimud --expand-seeds --apply")
                  else
                    mig!(doc, "migrating", "#{id} is current; migrating with its bin/yamimud --migrate")
                  end
          when "migrating"
            r = run_release(id, "--migrate", doc)
            unless r.ok?
              detail = r.output.lines.last(5).join(" ").strip[0, 500]
              schema = replayed_schema
              return migration_failed(doc, "migration failed before any step was applied: #{detail}") if schema == doc["from_schema"]

              doc = mig!(doc, "intervention_required", "migration failed part-way (data schema #{schema.inspect}): #{detail}")
              intervention!("migration to #{id} failed with the data at schema #{schema.inspect}; it can't be downgraded automatically",
                            backup: doc.dig("backup", "name"))
              return EXIT_INTERVENTION
            end
            doc = if Array(doc["expansions"]).empty?
                    mig!(doc, "validating", "migrated to schema #{@activator.data_schema}; checking the data")
                  else
                    mig!(doc, "expanding", "migrated to schema #{@activator.data_schema}; applying the world expansion #{doc['expansions'].join(', ')}")
                  end
          when "expanding"
            r = run_release(id, ["--expand-seeds", "--apply"], doc)
            unless r.ok?
              detail = r.output.lines.reject { |l| l.strip.empty? }.last(4).join(" ").strip[0, 500]
              if expansion_touched?(doc) || doc["from_schema"] != doc["to_schema"]
                doc = mig!(doc, "intervention_required", "the world expansion failed after the data changed: #{detail}")
                intervention!("the world expansion for #{id} failed with the data changed; it can't be undone automatically " \
                              "(the verified backup #{doc.dig('backup', 'name')} holds the data from before)", backup: doc.dig("backup", "name"))
                return EXIT_INTERVENTION
              end
              return migration_failed(doc, "the world expansion was refused before anything changed: #{detail}")
            end
            doc = mig!(doc, "validating", "world expansion #{doc['expansions'].join(', ')} applied; checking the data")
          when "validating"
            r = run_release(id, "--fsck", doc)
            schema = @activator.data_schema
            unless r.ok? && schema == doc["to_schema"]
              doc = mig!(doc, "intervention_required", "the migrated data failed its check (schema #{schema.inspect}): #{r.output.lines.last(3).join(' ').strip[0, 300]}")
              intervention!("the data migrated for #{id} failed validation; nothing was started", backup: doc.dig("backup", "name"))
              return EXIT_INTERVENTION
            end
            unless Array(doc["expansions"]).empty?
              v = run_release(id, ["--expand-seeds", "--verify"], doc)
              unless v.ok?
                doc = mig!(doc, "intervention_required", "the expanded world failed its check: #{v.output.lines.last(3).join(' ').strip[0, 300]}")
                intervention!("the world expanded for #{id} failed validation; nothing was started", backup: doc.dig("backup", "name"))
                return EXIT_INTERVENTION
              end
            end
            doc = mig!(doc, "starting", "data schema #{schema}, fsck clean#{Array(doc['expansions']).empty? ? '' : ', expanded world verified'}; starting #{id}")
          when "starting", "verifying"
            if @activator.confirmed?(doc["id"])
              # verified and recorded as last known good; only the records
              # after that were interrupted
              dep = (@state["deployment"] || {}).merge("id" => doc["id"], "release_id" => id, "maintenance" => true)
              complete!(dep)
              log("migration #{doc['id']}: #{id} had been confirmed as last known good; completed")
              return nil
            end
            @state["deployment"] = { "id" => doc["id"], "release_id" => id, "phase" => "activated",
                                     "activated_at" => Time.now.utc.iso8601, "maintenance" => true }
            @deploy_started = nil
            @deploy_boot = nil
            save_state!
            mig!(doc, "verifying", "#{id} started; verifying for #{window}s") if doc["state"] == "starting"
            # the migrated release starts afresh and is verified from the
            # start (its data can't go back; a failure needs an administrator)
            return :resumed
          else
            return nil
          end
        end
      end

      # Whether the world expansion step changed the data (its ledger
      # records the expansions since the step began, or the storage journal
      # holds a committed transaction a restart would complete).
      def expansion_touched?(doc)
        dir = @config.path_for("storage.data_dir")
        led = begin
          JSON.parse(File.read(File.join(dir, World::SeedExpansion::APPLIED_FILE)))
        rescue Errno::ENOENT, JSON::ParserError
          {}
        end
        since = Array(doc["history"]).reverse.find { |h| h["state"] == "expanding" }&.dig("at").to_s
        recorded = Array(doc["expansions"]).any? { |k| led[k].is_a?(Hash) && led[k]["at"].to_s >= since && !since.empty? }
        recorded || YamiMUD::Journal.new(File.join(dir, "journal", "wal.jsonl"), fsync: false, create: false).pending.any?
      rescue StandardError
        true # unknown: assume it did
      end

      def activated?(doc)
        @layout.current_release_id == doc["release_id"] && @activator.registry(doc["release_id"])&.dig("digest") == doc["digest"]
      end

      def final_backup(doc)
        if (bk = doc["backup"]) && bk["verified"] && File.directory?(File.join(@config.path_for("storage.backup_dir"), bk["name"].to_s))
          return bk
        end

        mgr = BackupManager.new(data_dir: @config.path_for("storage.data_dir"), backup_dir: @config.path_for("storage.backup_dir"),
                                retention: [(@config["storage.backup_retention"] || 24).to_i, 2].max)
        name = File.basename(mgr.snapshot!("pre-migration-#{doc['id'].to_s[-6, 6]}"))
        fsck = mgr.check(name)
        raise StorageError, "backup #{name} failed its check: #{fsck.report.lines.first(3).join(' ').strip[0, 300]}" unless fsck.ok?

        { "name" => name, "verified" => true, "fsck_errors" => fsck.errors, "at" => Time.now.utc.iso8601 }
      end

      # Runs a step of the release (its own launcher). Its process group is
      # recorded, so a supervisor that died while it ran doesn't leave it
      # running beside the next attempt (stop_orphan_step).
      def run_release(id, flag, doc)
        exe = @layout.executable_for(id)
        flags = Array(flag)
        Sandbox.on_spawn = lambda do |pid|
          @state["migration_step"] = { "pgid" => pid, "flag" => flags.join(" "), "starttime" => proc_starttime(pid) }
          save_state!
        end
        Sandbox.run([RbConfig.ruby, exe, *@argv, *flags], chdir: File.dirname(File.dirname(exe)),
                                                        timeout: (@config["deployment.maintenance_timeout"] || 1800).to_i,
                                                        env: { "HOME" => ENV.fetch("HOME", "/"), "YAMIMUD_MIGRATION_ID" => doc["id"],
                                                               Config::MANAGED_CONTENT_ENV => managed_content })
      ensure
        Sandbox.on_spawn = nil
        @state.delete("migration_step")
        save_state!
      end

      def stop_orphan_step
        step = @state["migration_step"] or return
        pgid = step["pgid"].to_i
        if pgid.positive? && proc_starttime(pgid) == step["starttime"]
          log("stopping the #{step['flag']} step (pid #{pgid}) a previous supervisor left running")
          Sandbox.kill_group(pgid)
        end
        @state.delete("migration_step")
        save_state!
      end

      # The data's schema after replaying its storage journal (a step
      # committed to the journal but not yet applied counts), read with the
      # data lock held: never decided from a stale meta.json.
      def replayed_schema
        dir = @config.path_for("storage.data_dir")
        File.open(File.join(dir, Engine::LOCK), File::RDWR | File::CREAT, 0o600) do |lk|
          return nil unless lk.flock(File::LOCK_EX | File::LOCK_NB)

          store = Store.new(dir, fsync: @config["storage.fsync"] != false)
          store.recover!
          Migrator.new(store).schema
        end
      rescue StandardError => e
        log("data schema could not be read after replaying the journal: #{e.message}")
        nil
      end

      # Stopped before the data changed: the previous release, previous
      # content and pins come back, and it starts again.
      def migration_failed(doc, why)
        doc = mig!(doc, "failed", "#{why}; the data is unchanged")
        content_revert(doc["id"], "migration failed: #{why}")
        p = @activator.pointer
        if p["deployment"] == doc["id"] && %w[activating activated].include?(p["state"])
          @activator.restore!(deployment: doc["id"], reason: "migration failed")
        end
        finalize_journal("failed", "Migration failed (#{why}); the data is unchanged and the previous release runs again")
        nil
      end

      def journal_backup(dep_id)
        j = @journal.current
        j && j["id"] == dep_id ? j["backup"] : nil
      end

      def finalize_journal(outcome, detail)
        j = @journal.current
        @journal.finalize!(outcome: outcome, detail: detail) if j && Journal::IN_FLIGHT_STATES.include?(j["state"])
      rescue StandardError
        nil
      end
    end
  end
end
