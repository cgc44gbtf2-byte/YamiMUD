# frozen_string_literal: true

module YamiMUD
  # Raised into the game loop when guarded code (a command, hook, behaviour,
  # timer...) exceeds its time or resource budget. It deliberately does NOT
  # inherit from StandardError, so a script's own `rescue => e` cannot
  # swallow it; the engine's isolation boundaries rescue it explicitly.
  class ScriptTimeout < Exception # rubocop:disable Lint/InheritException
    attr_accessor :token
  end

  # A script exceeded its allocation or memory budget.
  class ScriptResourceError < ScriptTimeout; end

  module Security
    # Execution safeguards for trusted Ruby content running on the game loop.
    #
    # Interrupt safety: the game loop runs with ScriptTimeout deferred
    # (`Thread.handle_interrupt :never`). `Guard.section` enables it only
    # while content code runs, and `Guard.critical` defers it again around
    # every engine operation content can call (moving entities, spawning,
    # snapshots, scheduling, output buffering). A timeout can therefore never
    # leave engine state half-updated; it is delivered at the next safe point
    # inside the offending section. Stale interrupts (the section ended just
    # as the watchdog fired) are discarded instead of hitting the next script.
    #
    # Budgets per outermost section: wall time (`scripts.watchdog_seconds`),
    # object allocations (`scripts.max_allocations`) and RSS growth
    # (`scripts.max_memory_mb`).
    #
    # OS restrictions (`scripts.restrict_os`): inside sections, process and
    # shell control (system, backticks, exec, fork, spawn, popen, kill,
    # exit!, abort, trap and Signal.trap, Thread.new, ending a thread,
    # raising in another thread, pipe-open) raises ContentSecurityError. This
    # prevents accidents and obvious abuse by content code; it is not a
    # sandbox for hostile code, which Ruby cannot provide in-process.
    module Guard
      NEVER = { ScriptTimeout => :never }.freeze
      IMMEDIATE = { ScriptTimeout => :immediate }.freeze

      class << self
        attr_reader :watchdog

        # Fast-path state for `critical`, kept in module variables (no method
        # calls on the hot path): the watched thread, whether it is inside a
        # content section, and whether a critical operation already masks
        # interrupts there. Maintained by Watchdog#enter.
        attr_accessor :guarded, :deferring

        def install(watchdog)
          @watchdog = watchdog
          @target = watchdog.target
          @guarded = false
          @deferring = false
        end

        def uninstall
          @watchdog = nil
          @target = nil
          @guarded = false
        end
        def restrict_os=(value)
          @restrict_os = value
          Restrictions.install! if value
        end

        def restrict_os? = !!@restrict_os

        def section(label, &block)
          w = @watchdog
          return contain(label, &block) unless w && Thread.current.equal?(w.target)

          contain(label) { w.enter(label, &block) }
        end

        # What the boundaries that run content rescue, and so let pass.
        EXPECTED = [StandardError, ScriptError, SystemStackError, SystemExit, ScriptTimeout].freeze

        # Anything else content raises would pass every boundary and the
        # game loop's own rescue, and stop the server: it becomes a
        # ContentFailure (found by the 0.27.0 hostile-content test).
        def contain(label)
          yield
        rescue *EXPECTED
          raise
        rescue Exception => e # rubocop:disable Lint/RescueException
          raise ContentFailure, "#{label}: #{e.class}: #{e.message}", cause: e
        end

        # Engine operations: never interrupted half-way. The loop's default
        # is already :never; only inside a script section on the watched
        # thread can a timeout arrive, so that is the only case that pays.
        # Nested critical operations (Session#write -> Connection#write ->
        # transmit) only mask once: the outermost mask already covers them.
        # A content section entered inside a critical operation starts with
        # this flag cleared (Watchdog#enter), so its own engine calls mask
        # again.
        def critical(&)
          return yield if !@guarded || @deferring || !Thread.current.equal?(@target)

          @deferring = true
          begin
            Thread.handle_interrupt(NEVER, &)
          ensure
            @deferring = false
          end
        end

        # Engine code that may use restricted operations (e.g. copyover exec).
        def privileged
          prev = Thread.current[:yamimud_privileged]
          Thread.current[:yamimud_privileged] = true
          yield
        ensure
          Thread.current[:yamimud_privileged] = prev
        end

        # True while content code runs on the loop thread.
        def restricted?
          return false unless @restrict_os

          w = @watchdog
          w && Thread.current.equal?(w.target) && w.in_section? && !Thread.current[:yamimud_privileged]
        end
      end
    end

    # Process/shell control blocked inside guarded sections.
    module Restrictions
      KERNEL = %i[system ` exec fork spawn exit! abort trap syscall].freeze
      PROCESS = %i[spawn fork exec kill exit! daemon setrlimit].freeze

      def self.denied!(name)
        raise ContentSecurityError, "#{name} is not allowed in content code"
      end

      def self.install!
        return if @installed

        @installed = true
        # The same checks twice: private for every object (as Kernel's own
        # instance methods are; define_method made them public, so every
        # object answered system, spawn, fork... publicly until 1.0.0) and
        # public on Kernel itself (Kernel.exec, Kernel.system: module
        # functions, which the copyover's re-exec uses).
        build = lambda do |private_methods|
          Module.new do
            KERNEL.each do |m|
              define_method(m) do |*args, **kw, &blk|
                Restrictions.denied!("Kernel##{m}") if Guard.restricted?
                super(*args, **kw, &blk)
              end
            end
            define_method(:open) do |*args, **kw, &blk|
              Restrictions.denied!("pipe open") if Guard.restricted? && args.first.to_s.start_with?("|")
              super(*args, **kw, &blk)
            end
            private(*KERNEL, :open) if private_methods
          end
        end
        instances = build.call(true)
        ::Kernel.prepend(instances)
        ::Object.prepend(instances) # private Kernel methods called on self
        ::Kernel.singleton_class.prepend(build.call(false))
        process = Module.new do
          PROCESS.each do |m|
            define_method(m) do |*args, **kw, &blk|
              Restrictions.denied!("Process.#{m}") if Guard.restricted?
              super(*args, **kw, &blk)
            end
          end
        end
        ::Process.singleton_class.prepend(process)
        io = Module.new do
          define_method(:popen) do |*args, **kw, &blk|
            Restrictions.denied!("IO.popen") if Guard.restricted?
            super(*args, **kw, &blk)
          end
        end
        ::IO.singleton_class.prepend(io)
        thread = Module.new do
          %i[new start fork].each do |m|
            define_method(m) do |*args, **kw, &blk|
              Restrictions.denied!("Thread.#{m}") if Guard.restricted?
              super(*args, **kw, &blk)
            end
          end
        end
        ::Thread.singleton_class.prepend(thread)
        # (0.27.0) Signal handlers are the engine's (graceful shutdown,
        # reload); and threads other than its own, and its own thread's
        # life, are not content's to end: killing the loop thread stops the
        # server, killing the watchdog lifts every time limit.
        signal = Module.new do
          define_method(:trap) do |*args, &blk|
            Restrictions.denied!("Signal.trap") if Guard.restricted?
            super(*args, &blk)
          end
        end
        ::Signal.singleton_class.prepend(signal)
        threads = Module.new do
          %i[kill exit terminate].each do |m|
            define_method(m) do |*args|
              Restrictions.denied!("Thread##{m}") if Guard.restricted?
              super(*args)
            end
          end
          define_method(:raise) do |*args, **kw|
            Restrictions.denied!("Thread#raise on another thread") if Guard.restricted? && !equal?(::Thread.current)
            super(*args, **kw)
          end
        end
        ::Thread.prepend(threads)
      end
    end

    # Background monitor for the game-loop thread.
    class Watchdog
      attr_reader :target

      def initialize(target: Thread.current, limit: 10, stall_warning: 1.0, metrics: Metrics.new,
                     max_allocations: nil, max_memory_mb: nil)
        @target = target
        @limit = limit.to_f
        @stall_warning = stall_warning.to_f
        @max_allocations = max_allocations
        @max_memory_kb = max_memory_mb && (max_memory_mb * 1024)
        @metrics = metrics
        @depth = 0
        @section = nil
        @heartbeat = now
        @running = false
        @lock = Mutex.new
        @tokens = 0
      end

      def start
        @running = true
        @thread = Thread.new { watch }
        @thread.name = "yamimud-watchdog"
        @thread.report_on_exception = false
        self
      end

      def stop
        @running = false
        @thread&.join(1)
      end

      def heartbeat! = (@heartbeat = now)
      def in_section? = @depth.positive?

      Section = Struct.new(:label, :token, :started, :deadline, :allocations, :rss)

      def enter(label)
        if @depth.zero?
          discard_stale_interrupt
          @lock.synchronize do
            @section = Section.new(label, @tokens += 1, now, now + @limit, GC.stat(:total_allocated_objects),
                                   @max_memory_kb && Metrics.rss_kb)
          end
        end
        @depth += 1
        installed = Guard.watchdog.equal?(self)
        if installed
          outer_deferring = Guard.deferring
          Guard.deferring = false # engine calls inside this section mask again
          Guard.guarded = true
        end
        token = @section&.token
        begin
          Thread.handle_interrupt(Guard::IMMEDIATE) { yield }
        rescue ScriptTimeout => e
          raise unless e.token && e.token != token

          # A stale interrupt meant for an earlier section: ignore it.
          nil
        end
      ensure
        if installed
          Guard.deferring = outer_deferring
          Guard.guarded = @depth > 1
        end
        @depth -= 1
        if @depth.zero?
          @lock.synchronize { @section = nil }
          # Interrupts the watchdog queued for this section but that were not
          # delivered (e.g. a re-armed second one) must not leak out of it.
          discard_stale_interrupt
        end
      end

      private

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def discard_stale_interrupt
        # (1.0.30) asked without a class: Ruby 3.1 crashes (segmentation fault)
        # when one is given and what waits is an exception object, as the
        # watchdog's is. Anything else pending is left as it was.
        return unless Thread.pending_interrupt?

        begin
          Thread.handle_interrupt(ScriptTimeout => :immediate) { nil }
        rescue ScriptTimeout
          nil
        end
      end

      def watch
        warned_for = nil
        while @running
          sleep 0.1
          @lock.synchronize do
            s = @section
            if s.nil?
              nil
            elsif @max_allocations && GC.stat(:total_allocated_objects) - s.allocations > @max_allocations
              interrupt(s, ScriptResourceError, "'#{s.label}' allocated more than #{@max_allocations} objects")
            elsif @max_memory_kb && s.rss && (rss = Metrics.rss_kb(fresh: true)) && rss - s.rss > @max_memory_kb
              interrupt(s, ScriptResourceError, "'#{s.label}' grew memory by more than #{@max_memory_kb / 1024}MB")
            elsif now > s.deadline
              interrupt(s, ScriptTimeout, "'#{s.label}' exceeded #{@limit}s")
            end
          end
          stalled = now - @heartbeat
          next unless stalled > @stall_warning && warned_for != @heartbeat

          warned_for = @heartbeat
          s = @section
          Log.warn(format("game loop stalled for %.2fs%s", stalled, s ? " in '#{s.label}'" : ""))
          @metrics.increment("loop.stalls")
        end
      rescue StandardError => e
        Log.exception(e, "watchdog")
      end

      # Called with @lock held, so the section cannot end concurrently.
      def interrupt(section, klass, message)
        section.deadline = now + @limit # re-arm in case it stays stuck
        section.allocations = GC.stat(:total_allocated_objects)
        section.rss = Metrics.rss_kb if section.rss
        Log.error("watchdog: #{message}; interrupting it")
        @metrics.increment(klass == ScriptTimeout ? "scripts.timeouts" : "scripts.resource_limits")
        error = klass.new("#{message}")
        error.token = section.token
        @target.raise(error) if @target.alive?
      end
    end
  end
end
