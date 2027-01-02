# frozen_string_literal: true

module YamiMUD
  # Timer-driven task scheduler backed by a binary min-heap.
  #
  # Runs entirely on the game loop thread; the loop sleeps in IO.select until
  # the next task is due or network input arrives. Tasks are isolated: a task
  # that raises is logged, and a repeating task that fails MAX_FAILURES times
  # in a row is cancelled so it cannot flood the log.
  class Scheduler
    MAX_FAILURES = 5

    # A scheduled unit of work.
    class Task
      attr_reader :id, :name, :owner, :interval, :callable
      attr_accessor :at, :seq, :failures, :scheduler, :queued, :done

      def initialize(id:, at:, interval:, name:, owner:, callable:)
        @id = id
        @at = at
        @interval = interval
        @name = name
        @owner = owner
        @callable = callable
        @failures = 0
        @cancelled = false
      end

      # Cancelling lets go of the work at once (the closure and whatever it
      # captured), and of the owner, rather than holding them until the
      # task's time comes round.
      def cancel!
        return if @cancelled

        @cancelled = true
        @scheduler&.cancelled(self)
        @callable = nil
        @owner = nil
      end

      def cancelled? = @cancelled
      def live? = !@cancelled && !@done
      def repeating? = !@interval.nil?
      def label = name || "task##{id}"
    end

    # Compact the heap when it holds this many cancelled tasks and they
    # outnumber the live ones.
    COMPACT_MIN = 1024

    def initialize(clock: nil)
      @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      @heap = []
      @seq = 0
      @ids = 0
      @by_owner = {}   # owner => [tasks] (appended; finished ones pruned in batches)
      @dead = 0        # cancelled tasks still in the heap
    end

    def now = @clock.call

    def after(delay, name: nil, owner: nil, &block)
      raise ArgumentError, "block required" unless block

      add(Task.new(id: @ids += 1, at: now + delay.to_f, interval: nil, name: name, owner: owner, callable: block))
    end

    def every(interval, name: nil, owner: nil, initial_delay: nil, &block)
      raise ArgumentError, "block required" unless block
      raise ArgumentError, "interval must be positive" unless interval.to_f.positive?

      first = now + (initial_delay || interval).to_f
      add(Task.new(id: @ids += 1, at: first, interval: interval.to_f, name: name, owner: owner, callable: block))
    end

    def cancel(task) = task&.cancel!

    def cancel_owner(owner)
      tasks = @by_owner.delete(owner) or return
      tasks.each { |t| t.cancel! if t.live? }
    end

    def size = @heap.size - @dead

    # Every task that waits (diagnostics; not for the game itself).
    def waiting = @heap.select(&:live?)

    def tasks_for(owner) = (@by_owner[owner] || []).select(&:live?)

    # Seconds until the next live task is due (0 if overdue), nil if idle.
    def next_due_in
      drop_dead_top
      top = @heap.first
      top && [top.at - now, 0.0].max
    end

    def run_due(max: 10_000)
      ran = 0
      current = now
      while ran < max && (task = @heap.first) && task.at <= current
        pop
        if task.cancelled?
          @dead -= 1
          next
        end

        ran += 1
        execute(task)
        if task.repeating? && !task.cancelled?
          task.at += task.interval
          task.at = current + task.interval if task.at <= current
          push(task)
        elsif !task.cancelled?
          task.done = true # (lets go of its work; its owner's list prunes it later)
          task.instance_variable_set(:@callable, nil)
        end
      end
      ran
    end

    # Task#cancel!: counted as dead if it is still waiting in the heap
    # (dropped when it surfaces, or compacted).
    def cancelled(task)
      return unless task.queued

      @dead += 1
      compact if @dead >= COMPACT_MIN && @dead * 2 > @heap.size
    end

    private

    def execute(task)
      Security::Guard.section("task #{task.label}") do
        if task.callable.arity.zero?
          task.callable.call
        else
          task.callable.call(task)
        end
      end
      task.failures = 0
    rescue StandardError, ScriptError, SystemStackError, SystemExit, ScriptTimeout => e
      task.failures += 1
      Log.exception(e, "scheduled task #{task.label}")
      if task.repeating? && task.failures >= MAX_FAILURES
        Log.error("scheduled task #{task.label} cancelled after #{MAX_FAILURES} consecutive failures")
        task.cancel!
      end
    end

    def less?(a, b) = a.at < b.at || (a.at == b.at && a.seq < b.seq)

    PRUNE_MIN = 16

    def add(task)
      task.scheduler = self
      unless (o = task.owner).nil?
        list = (@by_owner[o] ||= [])
        list << task
        # Finished and cancelled tasks leave an owner's list in batches: when
        # it doubles past what was live at the last pruning (amortised O(1)).
        if list.size >= PRUNE_MIN && list.size >= 2 * (list.instance_variable_get(:@live_after_prune) || 0) + PRUNE_MIN
          list.select!(&:live?)
          list.instance_variable_set(:@live_after_prune, list.size)
        end
      end
      push(task)
    end

    def drop_dead_top
      while (top = @heap.first) && top.cancelled?
        pop
        @dead -= 1
      end
    end

    # Rebuilds the heap without its cancelled tasks (a sorted array is a
    # valid heap; order among equal times is kept by seq).
    def compact
      @heap.each { |t| t.queued = false if t.cancelled? }
      @heap.reject!(&:cancelled?)
      @heap.sort! { |a, b| less?(a, b) ? -1 : (less?(b, a) ? 1 : 0) }
      @dead = 0
    end

    def push(task)
      task.seq = (@seq += 1)
      task.queued = true
      @heap << task
      i = @heap.size - 1
      while i.positive?
        parent = (i - 1) / 2
        break unless less?(@heap[i], @heap[parent])

        @heap[i], @heap[parent] = @heap[parent], @heap[i]
        i = parent
      end
      task
    end

    def pop
      return nil if @heap.empty?

      top = @heap.first
      top.queued = false
      last = @heap.pop
      unless @heap.empty?
        @heap[0] = last
        i = 0
        loop do
          l = (2 * i) + 1
          r = l + 1
          smallest = i
          smallest = l if l < @heap.size && less?(@heap[l], @heap[smallest])
          smallest = r if r < @heap.size && less?(@heap[r], @heap[smallest])
          break if smallest == i

          @heap[i], @heap[smallest] = @heap[smallest], @heap[i]
          i = smallest
        end
      end
      top
    end
  end
end
