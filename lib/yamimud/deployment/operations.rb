# frozen_string_literal: true

require "rbconfig"

module YamiMUD
  module Deployment
    # Background deployment operations (check, fetch, validate): each runs
    # in a worker process (bin/yamimud-deploy-worker), never on the game
    # loop. The worker writes its progress and result into
    # deployment/engine/ops/<id>.json; a waiter thread reaps it and hands
    # the result to the loop through the engine's Completions queue, where
    # it is recorded (the worker itself never touches the world or the
    # server's memory). Timeouts and cancellation kill the worker's whole
    # process group (and the candidate processes it started).
    class Operations
      KINDS = %w[check versions changes fetch validate prepare cleanup].freeze
      LIVE = %w[queued running].freeze
      ID = /\Aop-[0-9a-f]{12}\z/

      def initialize(system)
        @system = system
        @engine = system.engine
        @running = {} # id => {pid:, started:, timeout:, cancelled:}
        @tick = nil
      end

      # :process (always, in production). :thread only when a test injects
      # a GitHub transport double (a worker process can't see it); the work
      # still runs off the loop and reports through Completions.
      def runner = @system.client.instance_variable_get(:@transport) ? :thread : :process

      def layout = @system.layout
      def path(id) = File.join(layout.ops_dir, "#{id}.json")

      def timeout_for(kind)
        key = kind == "validate" ? "deployment.validation.timeout" : "deployment.operation_timeout"
        base = (@engine.config[key] || 600).to_i
        kind == "validate" ? base * 4 + (@engine.config["deployment.test_timeout"] || 120).to_i : base
      end

      # At boot: operations a previous process left running (a crash, a
      # restart, a copyover) are stopped with every process they started,
      # marked failed, and their temporary files removed. Nothing a dead
      # server started is ever reported as done.
      def reconcile!
        return [] unless File.directory?(layout.ops_dir)

        Dir.glob(File.join(layout.ops_dir, "op-*.json")).filter_map do |f|
          doc = JSON.parse(File.read(f)) rescue next # rubocop:disable Style/RescueModifier
          next unless LIVE.include?(doc["state"])

          id = doc["id"]
          kill_now(doc["pid"]) if worker_process?(doc["pid"], id)
          Array(doc["children"]).each { |g| kill_now(g) }
          doc.merge!("state" => "failed", "error" => "interrupted: the server restarted while it ran", "finished_at" => Time.now.utc.iso8601)
          AtomicFile.write(f, JSON.generate(doc))
          cleanup_artifacts(doc)
          Log.warn("deployment operation #{id} (#{doc['kind']}) was interrupted by a restart; stopped and marked failed")
          id
        end
      end

      # Starts an operation; on_done.(op) runs on the game loop when it ends.
      # Holds the single operation slot while something the operation needs
      # is prepared on the loop's side (a data snapshot on the writer). The
      # returned record is the operation's; start(..., id:) then uses it.
      def reserve!(kind, by:)
        raise Error, "a #{busy_kind} operation is already running (#{busy_id}); wait for it or cancel it" if busy?

        layout.ensure_engine_directories!
        id = "op-#{SecureRandom.hex(6)}"
        doc = { "id" => id, "kind" => kind, "by" => by, "state" => "queued", "created_at" => Time.now.utc.iso8601,
                "progress" => [{ "at" => Time.now.utc.iso8601, "message" => "waiting for a consistent data snapshot" }] }
        AtomicFile.write(path(id), JSON.generate(doc), fsync: true)
        @running[id] = { pid: nil, started: mono, timeout: timeout_for(kind), kind: kind, cancelled: false, by: by, reserved: true }
        ensure_tick
        read(id)
      end

      def unreserve!
        @running.delete_if { |_, r| r[:reserved] }
      end

      def fail_reserved!(op, error)
        doc = (read_raw(op["id"]) || op).merge("state" => "failed", "error" => error, "finished_at" => Time.now.utc.iso8601)
        AtomicFile.write(path(op["id"]), JSON.generate(doc))
        Log.audit("DEPLOYMENT operation #{op['id']} failed: #{ConfigHelpers.redact_text(error)}")
      end

      def start(kind, params = {}, by:, id: nil, &on_done)
        raise ValidationError, "unknown deployment operation #{kind}" unless KINDS.include?(kind)
        raise Error, "a #{busy_kind} operation is already running (#{busy_id}); wait for it or cancel it" if busy?

        layout.ensure_engine_directories!
        id ||= "op-#{SecureRandom.hex(6)}"
        spec = { "id" => id, "kind" => kind, "params" => params, "by" => by, "state" => "queued",
                 "created_at" => Time.now.utc.iso8601, "progress" => [],
                 "config" => ConfigHelpers.strip_secrets(@engine.config.data), "root" => @engine.config.root,
                 "config_path" => @engine.config.path, "timeout" => timeout_for(kind) }
        AtomicFile.write(path(id), JSON.generate(spec), fsync: true)
        return start_thread(id, spec, by, &on_done) if runner == :thread

        token = (kind == "validate" ? nil : ConfigHelpers.resolve_token(@engine.config, layout: layout))
        argv = [RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud-deploy-worker"), path(id)]
        r, w = IO.pipe
        pid = Security::Guard.privileged do
          Process.spawn(Sandbox.clean_env("YAMIMUD_LANDLOCKED" => ENV.fetch("YAMIMUD_LANDLOCKED", nil)), *argv,
                        chdir: layout.engine_dir, pgroup: true, unsetenv_others: true, in: r,
                        out: File::NULL, err: File.join(layout.ops_dir, "#{id}.err"), close_others: true)
        end
        r.close
        begin
          w.write(JSON.generate({ "token" => token }))
        rescue Errno::EPIPE
          nil
        ensure
          w.close
        end
        @running[id] = { pid: pid, started: mono, timeout: spec["timeout"], kind: kind, cancelled: false, by: by }
        Log.audit("DEPLOYMENT #{kind.upcase} started as #{id} by #{by}")
        Security::Guard.privileged do
          Thread.new do
            Thread.current.name = "deploy-#{id}"
            Process.wait(pid)
          rescue Errno::ECHILD
            nil
          ensure
            @engine.completions.push(->(oid) { finished(oid, &on_done) }, id)
          end
        end
        ensure_tick
        read(id)
      end

      def start_thread(id, spec, by, &on_done)
        @running[id] = { pid: nil, started: mono, timeout: spec["timeout"], kind: spec["kind"], cancelled: false, by: by }
        Security::Guard.privileged do
          Thread.new do
            WorkerMain.run_inline(path(id), @system.client, -> { @running.dig(id, :cancelled) })
          ensure
            @engine.completions.push(->(oid) { finished(oid, &on_done) }, id)
          end
        end
        ensure_tick
        read(id)
      end

      def busy? = !@running.empty?
      def busy_id = @running.keys.first
      def busy_kind = @running.values.first&.dig(:kind)

      def read(id)
        return nil unless ID.match?(id.to_s)

        doc = JSON.parse(File.read(path(id)))
        doc.except("config")
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      def list(limit: 10)
        return [] unless File.directory?(layout.ops_dir)

        Dir.glob(File.join(layout.ops_dir, "op-*.json")).sort_by { |f| -File.mtime(f).to_f }.first(limit)
           .filter_map { |f| read(File.basename(f, ".json")) }
      end

      def cancel(id, by:)
        run = @running[id] or raise ValidationError, "operation #{id} is not running"
        run[:cancelled] = true
        Log.audit("DEPLOYMENT operation #{id} cancelled by #{by}")
        kill(run[:pid], id)
        true
      end

      # Waits for every running operation (tests and shutdown).
      def wait_all(timeout: 600)
        deadline = mono + timeout
        until @running.empty? || mono > deadline
          @engine.completions.drain
          sleep 0.05
        end
        @running.empty?
      end

      def stop!
        @tick&.cancel!
        @tick = nil
        @running.each { |id, r| kill(r[:pid], id) }
      end

      private

      def mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def ensure_tick
        return if @tick && !@tick.cancelled?

        @tick = @engine.scheduler.every(0.5, name: "deployment operations") do
          @running.each do |id, r|
            next if r[:reserved] || r[:timed_out] || mono - r[:started] < r[:timeout]

            r[:timed_out] = true
            Log.warn("deployment operation #{id} timed out after #{r[:timeout]}s; killing it and its processes")
            kill(r[:pid], id)
          end
          if @running.empty?
            @tick&.cancel!
            @tick = nil
          end
        end
      end

      # TERM the worker's group (its handler stops the candidate processes
      # it started), then KILL what is left; off the game loop.
      def kill(pid, id = nil)
        kids = id ? Array(read_raw(id)&.dig("children")) : []
        return unless pid || !kids.empty?

        Security::Guard.privileged do
          Thread.new do
            Sandbox.kill_group(pid) if pid
            kids.each { |g| Sandbox.kill_group(g, grace: 1) }
          end
        end
      end

      # Kills a process group that is not (or no longer) our child.
      def kill_now(pgid)
        return unless pgid.to_i.positive?

        Process.kill("TERM", -pgid.to_i)
        deadline = mono + 2
        sleep 0.05 while Sandbox.group_alive?(pgid.to_i) && mono < deadline
        Process.kill("KILL", -pgid.to_i) if Sandbox.group_alive?(pgid.to_i)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end

      def worker_process?(pid, id)
        return false unless pid.to_i.positive?

        File.read("/proc/#{pid.to_i}/cmdline").split("\0").any? { |a| a.end_with?("#{id}.json") }
      rescue SystemCallError
        false
      end

      def read_raw(id)
        JSON.parse(File.read(path(id)))
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      # Temporary files an operation leaves when it is killed: validation
      # scratch copies, partial downloads, a half-staged tree, a snapshot.
      def cleanup_artifacts(doc)
        st = layout.staging_dir
        if doc["pid"].to_i.positive?
          Dir.glob(File.join(st, ".validate-#{doc['pid'].to_i}-*")).each { |d| Manifest.remove_tree!(d) }
        end
        Dir.glob(File.join(st, ".*.tar.gz{,.part}")).each { |f| FileUtils.rm_f(f) }
        if doc["kind"] == "fetch"
          Dir.children(st).each do |n|
            dir = File.join(st, n)
            next unless layout.valid_release_id?(n) && File.directory?(dir) && !File.file?(File.join(st, "#{n}.meta.json"))

            Manifest.remove_tree!(dir) # (never recorded: a fetch that didn't finish)
          end
        end
        if doc["kind"] == "prepare" && !ContentState.open?(layout)
          cd = @engine.config.path_for("game.content_dir")
          Dir.glob(File.join(cd.to_s, "*#{ContentState::SUFFIX_NEXT}")).each { |d| Manifest.remove_tree!(d) } if cd
        end
        if (snap = doc.dig("params", "snapshot")) && File.directory?(snap.to_s) && snap.to_s.start_with?("#{layout.snapshots_dir}/")
          Manifest.remove_tree!(snap)
        end
      rescue SystemCallError => e
        Log.warn("deployment operation cleanup: #{e.message}")
      end

      def finished(id)
        run = @running.delete(id) || {}
        raw = read_raw(id) || {}
        op = read(id) || { "id" => id, "state" => "failed" }
        # Processes the worker started that are still alive: the work is
        # not finished, whatever the worker wrote.
        left = Array(raw["children"]).select { |g| Sandbox.group_alive?(g.to_i) }
        left.each { |g| kill_now(g) }
        if run[:timed_out] || run[:cancelled] || !left.empty? || !%w[done failed].include?(op["state"])
          op["state"] = "failed"
          op["error"] = if run[:timed_out] then "timed out after #{run[:timeout]}s"
                        elsif run[:cancelled] then "cancelled"
                        elsif !left.empty? then "#{left.size} process group(s) it started were still running (killed)"
                        else op["error"] || "worker stopped unexpectedly#{err_tail(id)}"
                        end
          doc = raw.merge(op)
          AtomicFile.write(path(id), JSON.generate(doc))
        end
        cleanup_artifacts(raw.merge(op)) unless op["state"] == "done" && op["kind"] != "validate"
        FileUtils.rm_f(File.join(layout.ops_dir, "#{id}.err")) if op["state"] == "done"
        Log.audit("DEPLOYMENT operation #{id} #{op['state']}#{op['error'] ? ": #{ConfigHelpers.redact_text(op['error'])}" : ''}")
        @system.operation_finished(op)
        yield op if block_given?
      end

      # (1.0.20) The error itself: Ruby writes it first and its backtrace
      # ("from ...") after, so the last lines alone lost what went wrong.
      # The error line, and the last line when it says more.
      def err_tail(id)
        lines = File.read(File.join(layout.ops_dir, "#{id}.err")).lines.map(&:strip).reject(&:empty?)
        return "" if lines.empty?

        head = lines.find { |l| !l.start_with?("from ") } || lines.first
        last = lines.last
        t = last == head || last.start_with?("from ") ? head : "#{head} ... #{last}"
        " (#{ConfigHelpers.redact_text(t)[0, 400]})"
      rescue SystemCallError
        ""
      end
    end
  end
end
