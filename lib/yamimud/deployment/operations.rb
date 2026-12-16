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
      KINDS = %w[check versions changes fetch validate].freeze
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

      # Starts an operation; on_done.(op) runs on the game loop when it ends.
      def start(kind, params = {}, by:, &on_done)
        raise ValidationError, "unknown deployment operation #{kind}" unless KINDS.include?(kind)
        raise Error, "a #{busy_kind} operation is already running (#{busy_id}); wait for it or cancel it" if busy?

        layout.ensure_engine_directories!
        id = "op-#{SecureRandom.hex(6)}"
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
        kill(run[:pid])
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
        @running.each_value { |r| kill(r[:pid]) }
      end

      private

      def mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def ensure_tick
        return if @tick && !@tick.cancelled?

        @tick = @engine.scheduler.every(0.5, name: "deployment operations") do
          @running.each do |id, r|
            next if r[:timed_out] || mono - r[:started] < r[:timeout]

            r[:timed_out] = true
            Log.warn("deployment operation #{id} timed out after #{r[:timeout]}s; killing it and its processes")
            kill(r[:pid])
          end
          if @running.empty?
            @tick&.cancel!
            @tick = nil
          end
        end
      end

      # TERM the worker's group (its handler stops the candidate processes
      # it started), then KILL what is left; off the game loop.
      def kill(pid)
        return unless pid

        Security::Guard.privileged { Thread.new { Sandbox.kill_group(pid) } }
      end

      def finished(id)
        run = @running.delete(id) || {}
        op = read(id) || { "id" => id, "state" => "failed" }
        if run[:timed_out] || run[:cancelled] || !%w[done failed].include?(op["state"])
          op["state"] = "failed"
          op["error"] = if run[:timed_out] then "timed out after #{run[:timeout]}s"
                        elsif run[:cancelled] then "cancelled"
                        else op["error"] || "worker stopped unexpectedly#{err_tail(id)}"
                        end
          doc = (JSON.parse(File.read(path(id))) rescue {}).merge(op) # rubocop:disable Style/RescueModifier
          AtomicFile.write(path(id), JSON.generate(doc))
        end
        FileUtils.rm_f(File.join(layout.ops_dir, "#{id}.err")) if op["state"] == "done"
        Log.audit("DEPLOYMENT operation #{id} #{op['state']}#{op['error'] ? ": #{ConfigHelpers.redact_text(op['error'])}" : ''}")
        @system.operation_finished(op)
        yield op if block_given?
      end

      def err_tail(id)
        t = File.read(File.join(layout.ops_dir, "#{id}.err")).lines.last(3).join(" ").strip
        t.empty? ? "" : " (#{ConfigHelpers.redact_text(t)[0, 300]})"
      rescue SystemCallError
        ""
      end
    end
  end
end
