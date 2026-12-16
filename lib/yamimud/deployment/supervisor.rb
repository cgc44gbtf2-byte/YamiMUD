# frozen_string_literal: true

require "rbconfig"

module YamiMUD
  module Deployment
    # The deployment supervisor (bin/yamimud-supervisor): starts the server
    # from `current`, carries out its activation requests (it is not
    # sandboxed; the server may be), and watches each deployment:
    #
    #   - every activation starts a verification window of its own, timed
    #     from the activation (never from when the server first started),
    #     and the server's heartbeat names the release and boot it runs, so a
    #     copyover into a new release is seen even with the same pid;
    #   - the release becomes last known good only when the server reports
    #     its health checks passed for the whole window and the supervisor
    #     has seen it alive (heartbeats) throughout;
    #   - a crash or a hang (stale heartbeat) during the window fails the
    #     deployment: with the auto_on_crash policy, `current` goes back to
    #     the last known good release, but only when that release runs on the
    #     production data's schema; otherwise, or with the manual policy, or
    #     after too many failures in a row, the supervisor stops and records
    #     that an administrator must intervene (restoring an older backup is
    #     never automatic);
    #   - a maintenance request (a migration) is carried out after the server
    #     has stopped: activate, migrate with the candidate's own
    #     bin/yamimud --migrate, check the data, and only then start it.
    #
    # Its state (failures, the deployment being verified, any intervention)
    # is kept in deployment/supervisor/state.json and survives its restarts.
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
        @activator = Activator.new(config, @layout)
        @journal = Journal.new(@layout)
        @stop = false
        @child = nil
        @state = load_state
      end

      def window = (@config["deployment.health_check_timeout"] || 15).to_i.clamp(2, 3600)
      def max_failures = (@config["deployment.max_attempts"] || 3).to_i.clamp(1, 20)
      def heartbeat_timeout = (@config["deployment.heartbeat_timeout"] || 30).to_i.clamp(3, 3600)
      def boot_timeout = (@config["deployment.boot_timeout"] || 120).to_i.clamp(5, 3600)
      def auto_rollback? = @config["deployment.rollback_policy"].to_s != "manual"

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
        AtomicFile.write(@layout.supervisor_state_path, JSON.pretty_generate(@state), fsync: true)
      end

      def presence!
        AtomicFile.write(@layout.supervisor_presence_path,
                         JSON.generate({ "pid" => Process.pid, "child" => @child, "heartbeat_at" => Time.now.utc.iso8601 }))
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
        save_state!
      end

      # -- the loop -------------------------------------------------------------

      def run(once: false)
        @layout.ensure_directories!
        if (iv = @state["intervention"])
          log("not starting: intervention required since #{iv['at']}: #{iv['reason']} (after fixing it: bin/yamimud-supervisor --clear-intervention)")
          return EXIT_INTERVENTION
        end
        if (r = @activator.recover!)
          log("recovered an interrupted activation: #{r.inspect}")
        end
        if @layout.current_release_id.nil? && @config["deployment.register_baseline"] != false && @config["deployment.enabled"]
          id = @activator.register_baseline!(root: @launcher_root)
          log("registered baseline release #{id}")
        end
        trap_signals
        loop do
          status = run_child
          return 0 if @stop
          return 0 if status.nil?

          outcome = after_exit(status)
          return outcome if outcome.is_a?(Integer)
          return(status.success? ? 0 : 1) if once

          sleep 1
        end
      ensure
        FileUtils.rm_f(@layout.supervisor_presence_path) if @layout
      end

      def trap_signals
        %w[INT TERM].each do |sig|
          Signal.trap(sig) do
            @stop = true
            begin
              Process.kill(sig, @child) if @child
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

      def child_env
        { "YAMIMUD_SUPERVISOR_PID" => Process.pid.to_s }
      end

      # Runs the server until it exits; returns its status.
      def run_child
        presence!
        @child = Process.spawn(child_env, RbConfig.ruby, launcher, *@argv)
        @child_started = mono
        @last_beat = nil
        log("started server pid #{@child} from #{File.dirname(File.dirname(launcher))}")
        status = nil
        last_presence = 0.0
        until status
          sleep @poll
          if mono - last_presence >= 1
            presence!
            last_presence = mono
          end
          handle_requests
          watch
          if @kill_at && mono > @kill_at
            begin
              Process.kill("KILL", @child)
            rescue Errno::ESRCH
              nil
            end
            @kill_at = nil
          end
          _, status = Process.wait2(@child, Process::WNOHANG)
        end
        @kill_at = nil
        @child = nil
        status
      end

      def mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def handle_requests
        @activator.process_requests!(expect_pid: @child).each do |req, res|
          log("request #{req['kind']} #{req['release_id']} (#{req['deployment']}): #{res['ok'] ? 'done' : "refused: #{res['error']}"}")
          next unless res["ok"]

          case req["kind"]
          when "activate"
            @state["deployment"] = { "id" => req["deployment"], "release_id" => req["release_id"], "phase" => "activated",
                                     "activated_at" => Time.now.utc.iso8601, "activated_mono" => nil, "previous" => res["previous"] }
            @deploy_started = mono
            @deploy_boot = nil
          when "rollback"
            @state["deployment"] = (@state["deployment"] || {}).merge("phase" => "rolled_back", "rolled_back_to" => res["release_id"])
            @deploy_started = nil
          when "restore"
            @state["deployment"] = (@state["deployment"] || {}).merge("phase" => "restored")
            @deploy_started = nil
          when "maintenance"
            @state["maintenance"] = req
          end
          save_state!
        end
      end

      def heartbeat
        st = File.stat(@layout.heartbeat_path)
        doc = JSON.parse(File.read(@layout.heartbeat_path))
        doc.merge("age" => Time.now - st.mtime)
      rescue StandardError
        nil
      end

      # Watches the server and the deployment being verified.
      def watch
        hb = heartbeat
        hb = nil unless hb && hb["pid"] == @child
        @last_beat = mono if hb && hb["age"] < 3
        dep = @state["deployment"]
        verifying = dep && dep["phase"] == "activated"
        if verifying
          @deploy_started ||= mono # (supervisor restarted mid-window: the window starts again)
          if hb && hb["deployment"] == dep["id"] && (hb["release_id"] == dep["release_id"] || hb["live"])
            if @deploy_boot != hb["boot_id"]
              @deploy_boot = hb["boot_id"]
              @deploy_seen = mono
              log("deployment #{dep['id']}: #{dep['release_id']} booted (pid #{hb['pid']}, boot #{hb['boot_id']}); verifying for #{window}s")
            end
            report = Health.read_report(@layout, dep["id"])
            if report && report["state"] == "healthy" && report["boot_id"] == hb["boot_id"] && mono - @deploy_seen >= window
              healthy!(dep, hb)
            elsif report && report["state"] == "failed"
              # the server rolls back itself (copyover into the previous
              # release); if it doesn't, the grace period ends it
              kill_child("verification failed and no rollback followed") if mono - @deploy_started > window + 60
            end
          elsif mono - @deploy_started > boot_timeout
            kill_child("release #{dep['release_id']} did not report within #{boot_timeout}s of activation")
          end
        end
        return unless @last_beat && mono - @last_beat > heartbeat_timeout

        kill_child("no heartbeat for #{heartbeat_timeout}s (hung)")
      end

      def healthy!(dep, hb)
        id = hb["live"] ? dep["release_id"] : hb["release_id"] # (a live content update: the release whose content runs)
        reg = id && @activator.registry(id)
        @activator.record_last_known_good!(release_id: id, version: hb["version"], commit: reg&.dig("commit"),
                                           schema: hb["schema"], deployment: dep["id"])
        @state["deployment"] = dep.merge("phase" => "healthy", "healthy_at" => Time.now.utc.iso8601)
        @state["failures"] = 0
        save_state!
        log("deployment #{dep['id']}: #{id} healthy for #{window}s; recorded as last known good")
      end

      # TERM now, KILL if it is still there 10 seconds later (run_child).
      def kill_child(why)
        return unless @child && !@killed_for

        log("stopping server pid #{@child}: #{why}")
        @killed_for = why
        @kill_at = mono + 10
        begin
          Process.kill("TERM", @child)
        rescue Errno::ESRCH
          nil
        end
      end

      # Decides what happens after the server exited. Returns an exit code
      # to stop the supervisor, or nil to start the server again.
      def after_exit(status)
        if (req = @state.delete("maintenance"))
          save_state!
          return maintenance(req)
        end
        if status.success? && !@killed_for
          log("server exited normally")
          return 0
        end

        why = @killed_for || "exit #{status.exitstatus || status.termsig}"
        @killed_for = nil
        @state["failures"] = @state["failures"].to_i + 1
        cur = @layout.current_release_id
        (@state["by_release"] ||= {})[cur.to_s] = @state["by_release"][cur.to_s].to_i + 1
        save_state!
        dep = @state["deployment"]
        if dep && dep["phase"] == "activated"
          log("deployment #{dep['id']}: #{dep['release_id']} failed during verification (#{why})")
          @journal.note_failure!(dep["release_id"], "crashed during verification: #{why}")
          @state["deployment"] = dep.merge("phase" => "failed", "failed" => why)
          save_state!
          return deployment_failed(dep, why)
        end
        if @state["failures"] >= max_failures
          intervention!("the server failed #{@state['failures']} times in a row (last: #{why})")
          return EXIT_INTERVENTION
        end
        log("server failed (#{why}); restarting (#{@state['failures']}/#{max_failures})")
        nil
      end

      def deployment_failed(dep, why)
        backup = journal_backup(dep["id"])
        unless auto_rollback?
          intervention!("release #{dep['release_id']} failed (#{why}); rollback policy is manual", backup: backup)
          return EXIT_INTERVENTION
        end
        res = begin
          @activator.rollback!(nil, deployment: dep["id"], reason: why)
        rescue Error => e
          { "ok" => false, "error" => e.message }
        end
        unless res["ok"]
          intervention!("release #{dep['release_id']} failed (#{why}) and can't be rolled back automatically: #{res['error']}", backup: backup)
          return EXIT_INTERVENTION
        end
        log("rolled back current -> #{res['release_id']} (data schema unchanged)")
        finalize_journal("rolled_back", "Supervisor rolled back #{dep['release_id']} -> #{res['release_id']} after: #{why}")
        @state["deployment"] = dep.merge("phase" => "rolled_back", "rolled_back_to" => res["release_id"])
        save_state!
        if @state["failures"] >= max_failures
          intervention!("#{@state['failures']} failures in a row", backup: backup)
          return EXIT_INTERVENTION
        end
        nil
      end

      def maintenance(req)
        id = req["release_id"]
        log("maintenance #{req['deployment']}: activating #{id} and migrating the data with it")
        begin
          @activator.activate!(id, digest: req["digest"], deployment: req["deployment"], allow_schema_change: true)
        rescue Error, SystemCallError => e
          finalize_journal("failed", "maintenance refused: #{e.message}")
          log("maintenance refused: #{e.message}; starting the previous release")
          return nil
        end
        exe = @layout.executable_for(id)
        r = Sandbox.run([RbConfig.ruby, exe, *@argv, "--migrate"], chdir: File.dirname(File.dirname(exe)),
                                                                    timeout: (@config["deployment.maintenance_timeout"] || 1800).to_i,
                                                                    env: { "HOME" => ENV.fetch("HOME", "/") })
        if r.ok?
          log("migration with #{id} done and the data checked; starting it")
          @state["deployment"] = { "id" => req["deployment"], "release_id" => id, "phase" => "activated",
                                   "activated_at" => Time.now.utc.iso8601, "maintenance" => true }
          @deploy_started = mono
          @deploy_boot = nil
          save_state!
          return nil
        end
        detail = r.output.lines.last(5).join(" ").strip[0, 500]
        log("migration with #{id} FAILED: #{detail}")
        ok, why = begin
          p = @activator.pointer["previous"]
          p ? @activator.compatible?(p) : [false, "no previous release"]
        end
        backup = journal_backup(req["deployment"])
        if ok
          @activator.restore!(deployment: req["deployment"], reason: "migration failed")
          finalize_journal("failed", "Migration failed (#{detail}); the data is unchanged and the previous release runs again")
          return nil
        end
        intervention!("migration to #{id} failed and the data no longer matches the previous release (#{why}); " \
                      "restore the pre-deployment backup offline", backup: backup)
        EXIT_INTERVENTION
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
