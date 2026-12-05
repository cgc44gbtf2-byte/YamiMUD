# frozen_string_literal: true

module YamiMUD
  class Engine
    # One iteration of the event-driven main loop and its error accounting.
    # The phases are timed into the loop.* metrics.
    module GameLoop
      SLOW_ITERATION_MS = 50

      def loop_once
        drain_signals
        unit do
          @server.poll(compute_timeout, extra_readers: [@completions.io, *front_readers, *@metrics_http&.readers, *@studio&.readers],
                                        extra_writers: (@metrics_http&.writers || []) + (@studio&.writers || []))
          drain_front
        end
        @metrics_http&.poll
        @studio&.poll
        @watchdog&.heartbeat!
        phases = {}
        gc_before = GC.stat(:time)
        cpu_before = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID)
        t_start = clock
        t = t_start
        profile = @profile_alloc
        alloc = profile ? GC.stat(:total_allocated_objects) : 0
        allocs = profile ? {} : nil
        step = lambda do |name|
          now = clock
          phases[name] = (now - t) * 1000.0
          t = now
          next unless profile

          a2 = GC.stat(:total_allocated_objects)
          allocs[name] = a2 - alloc
          alloc = a2
        end
        unit { @completions.drain }
        step.("completions")
        process_input
        step.("input")
        unit { @scheduler.run_due }
        step.("tasks")
        if @jobs.pending?
          unit { @jobs.run }
          step.("jobs")
        end
        send_prompts
        durability_barrier if config["storage.durable_ack"]
        @server.flush_all
        step.("prompts")
        @state = :stopping if @stop_requested
        total = (t - t_start) * 1000.0
        @metrics.observe("loop.work_ms", total)
        phases.each { |name, ms| @metrics.observe("loop.#{name}_ms", ms) }
        allocs&.each { |name, n| @metrics.observe("alloc.#{name}", n) }
        gc_ms = GC.stat(:time) - gc_before
        cpu_ms = (Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID) - cpu_before) * 1000.0
        @metrics.observe("loop.cpu_ms", cpu_ms)
        @metrics.observe("loop.gc_ms", gc_ms) if gc_ms.positive?
        if total > SLOW_ITERATION_MS
          @metrics.increment("loop.slow_iterations")
          # cpu << total means the loop was waiting (OS scheduling, GVL), not working.
          Log.warn(format("slow loop iteration %.1fms (%s; cpu %.1fms, gc %dms)", total,
                          phases.map { |k, v| format("%s %.1f", k, v) }.join(", "), cpu_ms, gc_ms))
        end
        @watchdog&.heartbeat!
      rescue StandardError, ScriptError, SystemStackError, SecurityError, ScriptTimeout => e
        Log.exception(e, "main loop")
        record_loop_error
      end

      private

      # At most one command per session per iteration, only for connections
      # with a complete line queued (the Activity index). Sessions that are
      # busy or out of command tokens are re-marked and retried.
      def process_input
        activity = @server.activity
        conns = activity.take_input
        return if conns.empty?

        now = @scheduler.now
        conns.each do |c|
          next if c.closed? || !c.lines_pending?

          s = @sessions[c.id] or next
          if s.busy || !s.take_token(now)
            activity.input!(c)
            next
          end
          unit do
            s.receive(c.next_line)
            s.protocols&.msdp_update!
          end
          activity.input!(c) if c.lines_pending?
        end
      end

      # Prompts for sessions that received output or input (the prompt queue).
      def send_prompts
        return if @prompt_queue.empty?

        due = @prompt_queue.keys
        @prompt_queue.clear
        due.each do |s|
          next if s.closed?

          s.prompt_if_needed # a busy session is re-queued when it stops being busy
        end
      end

      def compute_timeout
        pulse = config["server.pulse"].to_f
        return 0 if @completions.pending? || @jobs.pending?
        if @server.activity.input?
          ready = @server.activity.input_connections.any? { |c| (s = @sessions[c.id]) && !s.busy }
          return 0.005 if ready
        end
        return 0.005 if @server.pending_work?

        due = @scheduler.next_due_in
        due ? due.clamp(0.0, pulse) : pulse
      end

      def record_loop_error
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @error_times << now
        @error_times.shift while @error_times.first < now - CRASH_WINDOW
        return if @error_times.size < CRASH_LIMIT

        Log.fatal("main loop is failing repeatedly (#{@error_times.size} errors in #{CRASH_WINDOW}s); shutting down")
        @stop_requested = "crash loop"
        @state = :stopping
      end

      def safely(what)
        yield
        true
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        false
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
