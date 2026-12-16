# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Post-deployment health verification, run by the server that a
    # deployment started (after its copyover, or its restart):
    #
    #   1. right after boot, every required check (below);
    #   2. then the verification window (deployment.health_check_timeout
    #      seconds): the game loop must keep answering on time and the
    #      checks must keep passing until it ends.
    #
    # Only then is the deployment "healthy" and the release recorded as last
    # known good: by the supervisor, from this server's report and its own
    # observation of the process, or by the server itself when it runs
    # without a supervisor. A failed check fails the deployment, which is
    # rolled back when the policy allows (System#health_failed).
    #
    # The heartbeat (deployment/engine/heartbeat.json, every second) tells
    # the supervisor which release, build and boot this process is running,
    # and that its loop is alive: a copyover into a new release keeps the pid
    # but changes the boot id, so the supervisor starts a new window.
    class Health
      CHECKS = %w[engine_identity engine_started world_loaded content_packs content_consistency persistence data_schema listeners
                  loop_responsive sessions_restored services fatal_errors].freeze

      attr_reader :report, :boot_id

      def initialize(engine, system)
        @engine = engine
        @system = system
        @boot_id = engine.instance_variable_get(:@boot_beat_id) || SecureRandom.hex(8) # (the id its first, booting beat used)
        @lags = []
        @report = nil
        @window_task = nil
        @heartbeat_task = nil
        @errors_at_boot = engine.instance_variable_get(:@log_errors_at_start) || Log.error_count
      end

      def layout = @system.layout

      # The first heartbeat, at the very start of a supervised boot (before
      # the world loads): the watchdog then allows the startup deadline
      # instead of the heartbeat timeout while it says "booting". Returns
      # the boot id.
      def self.boot_beat!(config)
        id = SecureRandom.hex(8)
        lay = Layout.new(config)
        lay.ensure_engine_directories!
        AtomicFile.write(lay.heartbeat_path, JSON.generate({ "pid" => Process.pid, "boot_id" => id, "state" => "booting",
                                                             "release_id" => lay.running_release_id, "version" => YamiMUD::VERSION,
                                                             "at" => Time.now.utc.iso8601 }))
        id
      rescue StandardError => e
        Log.warn("boot heartbeat not written: #{e.message}")
        nil
      end
      def window_seconds = (@engine.config["deployment.health_check_timeout"] || 15).to_i.clamp(2, 3600)
      def max_lag = (@engine.config["deployment.health_max_loop_lag"] || 2.0).to_f

      # -- heartbeat --------------------------------------------------------

      def start_heartbeat!
        return if @heartbeat_task

        beat
        expected = nil
        @heartbeat_task = @engine.scheduler.every(1, name: "deployment heartbeat") do
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @lags << (now - expected).abs if expected
          @lags.shift while @lags.size > 120
          expected = now + 1
          beat
        end
      end

      def stop!
        @heartbeat_task&.cancel!
        @window_task&.cancel!
        @heartbeat_task = @window_task = nil
      end

      def beat
        identity = running_identity
        doc = identity.merge("pid" => Process.pid, "boot_id" => @boot_id, "at" => Time.now.utc.iso8601,
                             "mono" => Process.clock_gettime(Process::CLOCK_MONOTONIC),
                             "state" => @engine.state.to_s, "deployment" => @report&.dig("deployment"),
                             "health" => @report&.dig("state"), "live" => @report&.dig("live"),
                             "lag" => (@lags.last(5).max || 0.0).round(3), "verifying_at" => @report&.dig("updated_at"))
        AtomicFile.write(layout.heartbeat_path, JSON.generate(doc))
      rescue StandardError => e
        Log.warn("deployment heartbeat failed: #{e.message}")
      end

      # What this process is actually running: its own release directory,
      # version and build (never what a request said it would be).
      def running_identity
        rel = layout.running_release_id
        reg = rel && @system.activator.registry(rel)
        { "release_id" => rel, "version" => YamiMUD::VERSION, "schema" => Migrator::CURRENT,
          "commit" => reg&.dig("commit"), "digest" => reg&.dig("digest"), "root" => YamiMUD::ROOT }
      end

      # -- checks -----------------------------------------------------------

      # target: the journal's target ({"release_id", "version", "commit"}).
      # final: the end of the window (checks still being computed fail).
      def run_checks(target, final: false)
        out = []
        add = ->(name, ok, detail) { out << { "name" => name, "ok" => ok ? true : false, "detail" => detail } }
        id = running_identity
        want_rel = target["release_id"]
        ok = (want_rel.nil? || id["release_id"] == want_rel) && (target["version"].nil? || target["version"] == id["version"])
        ok &&= target["commit"].nil? || id["commit"].nil? || target["commit"] == id["commit"]
        add.("engine_identity", ok, "running #{id['release_id'] || '(unmanaged)'} #{id['version']}; expected #{want_rel || '-'} #{target['version'] || '-'}")
        add.("engine_started", @engine.state == :running, "engine state #{@engine.state}")
        areas = @engine.world&.areas&.size.to_i
        add.("world_loaded", @engine.world && areas.positive?, "#{areas} area(s), #{@engine.world&.entity_count.to_i} entities")
        want = Array(@engine.config["game.content_packs"]).map(&:to_s)
        missing = want - @engine.loader.loaded.keys
        add.("content_packs", missing.empty?, missing.empty? ? "#{want.size} configured pack(s) registered" : "not registered: #{missing.join(', ')}")
        add.("content_consistency", *content_consistency(final))
        add.("persistence", *persistence_probe)
        schema = begin
          @engine.store.read_json(Migrator::META)&.dig("schema")
        rescue StandardError
          nil
        end
        add.("data_schema", schema == Migrator::CURRENT, "data schema #{schema.inspect}, engine #{Migrator::CURRENT}")
        listening = @engine.server&.running? && @engine.server.port
        add.("listeners", listening ? true : false, listening ? "listening on port #{@engine.server.port}" : "no listener")
        lag = @lags.max || 0.0
        add.("loop_responsive", lag <= max_lag, format("worst loop delay %.2fs (limit %.1fs)", lag, max_lag))
        rep = @engine.copyover_report
        if rep
          ok = rep["failed"].to_i.zero?
          add.("sessions_restored", ok, "#{rep['restored']}/#{rep['expected']} session(s) restored, #{rep['failed']} failed")
        else
          add.("sessions_restored", true, "no copyover sessions to restore")
        end
        dead = []
        dead << "writer" unless @engine.instance_variable_get(:@writer)&.alive?
        pool = @engine.instance_variable_get(:@hash_pool)
        dead << "hash workers" if pool.respond_to?(:alive?) && !pool.alive?
        add.("services", dead.empty?, dead.empty? ? "writer, scheduler and workers running" : "not running: #{dead.join(', ')}")
        errs = Log.error_count - @errors_at_boot
        add.("fatal_errors", errs.zero?, errs.zero? ? "no errors logged since start" : "#{errs} error(s) logged since start")
        out
      end

      # The packs this server runs against content.lock (when pinning is
      # enforced): every configured pack pinned, with the digest of the
      # files it loaded from. Digests are computed off the loop (System).
      def content_consistency(final)
        mode = @engine.config["game.content_pinning"].to_s
        lock = Content::Pinning.read_lock(@engine.config)
        return [true, "content pinning off"] if mode == "off" || (lock.nil? && mode != "required")

        cd = @system.content_digests
        cd = nil if cd && @digest_gen && cd["gen"].to_i < @digest_gen # (computed before this window: not evidence)
        return [!final, "pack digests still being computed"] unless cd && (cd["packs"] || cd["error"])
        return [false, "pack digests unavailable: #{cd['error']}"] if cd["error"]

        bad = cd["packs"].reject { |n, sha| sha && lock&.dig("packs", n, "sha256") == sha }.keys
        bad.empty? ? [true, "#{cd['packs'].size} pack(s) match content.lock"] : [false, "pack(s) differ from content.lock: #{bad.join(', ')}"]
      rescue StandardError => e
        [false, "content check failed: #{e.message}"]
      end

      def persistence_probe
        name = "deployment-probe-#{@boot_id}"
        path = File.join(@engine.data_dir, ".#{name}")
        AtomicFile.write(path, @boot_id)
        ok = File.read(path) == @boot_id
        File.delete(path)
        [ok, ok ? "data directory readable and writable" : "probe read back differently"]
      rescue StandardError => e
        [false, "data directory not writable: #{e.message}"]
      end

      # -- the verification of one deployment ----------------------------------

      # Starts verification for a deployment in flight (called once the
      # server has booted). Calls back on_result.("healthy"|"failed", report).
      def verify!(journal_entry, &on_result)
        target = journal_entry["target"] || {}
        # a live update is verified in the process that was already running:
        # only errors from now on count
        @errors_at_boot = Log.error_count if journal_entry["live"]
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @digest_gen = @system.refresh_content_digests! # (what this process now runs; off the loop)
        @lags.clear # (only the loop's pace during this window counts)
        @report = { "deployment" => journal_entry["id"], "state" => "verifying", "release_id" => target["release_id"],
                    "live" => journal_entry["live"] ? true : nil,
                    "boot_id" => @boot_id, "started_at" => Time.now.utc.iso8601, "window" => window_seconds, "checks" => [] }
        start_heartbeat!
        first = run_checks(target)
        finish = lambda do |state, checks|
          @window_task&.cancel!
          @window_task = nil
          @report = @report.merge("state" => state, "checks" => checks, "finished_at" => Time.now.utc.iso8601)
          write_report
          beat
          on_result&.call(state, @report)
        end
        @report["checks"] = first
        write_report
        return finish.("failed", first) unless first.all? { |c| c["ok"] }

        @window_task = @engine.scheduler.every(1, name: "deployment verification") do
          final = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started >= window_seconds
          checks = run_checks(target, final: final)
          if !checks.all? { |c| c["ok"] }
            finish.("failed", checks)
          elsif final
            finish.("healthy", checks)
          else
            @report["checks"] = checks
            @report["updated_at"] = Time.now.utc.iso8601
            write_report
          end
        end
        @report
      end

      def write_report
        return unless @report

        AtomicFile.write(File.join(layout.health_dir, "#{@report['deployment']}.json"), JSON.pretty_generate(@report))
      rescue StandardError => e
        Log.warn("deployment health report not written: #{e.message}")
      end

      def self.read_report(layout, deployment_id)
        return nil unless deployment_id.to_s.match?(/\A[A-Za-z0-9._-]{1,96}\z/)

        path = File.join(layout.health_dir, "#{deployment_id}.json")
        File.file?(path) ? JSON.parse(File.read(path)) : nil
      rescue JSON::ParserError
        nil
      end
    end
  end
end
