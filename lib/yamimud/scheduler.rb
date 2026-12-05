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
      attr_accessor :at, :seq, :failures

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

      def cancel! = (@cancelled = true)
      def cancelled? = @cancelled
      def repeating? = !@interval.nil?
      def label = name || "task##{id}"
    end

    def initialize(clock: nil)
      @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      @heap = []
      @seq = 0
      @ids = 0
    end

    def now = @clock.call

    def after(delay, name: nil, owner: nil, &block)
      raise ArgumentError, "block required" unless block

      push(Task.new(id: @ids += 1, at: now + delay.to_f, interval: nil, name: name, owner: owner, callable: block))
    end

    def every(interval, name: nil, owner: nil, initial_delay: nil, &block)
      raise ArgumentError, "block required" unless block
      raise ArgumentError, "interval must be positive" unless interval.to_f.positive?

      first = now + (initial_delay || interval).to_f
      push(Task.new(id: @ids += 1, at: first, interval: interval.to_f, name: name, owner: owner, callable: block))
    end

    def cancel(task) = task&.cancel!

    def cancel_owner(owner)
      @heap.each { |t| t.cancel! if t.owner == owner }
    end

    def size = @heap.count { |t| !t.cancelled? }

    def tasks_for(owner) = @heap.select { |t| t.owner == owner && !t.cancelled? }

    # Seconds until the next live task is due (0 if overdue), nil if idle.
    def next_due_in
      pop while (top = @heap.first) && top.cancelled?
      top = @heap.first
      top && [top.at - now, 0.0].max
    end

    def run_due(max: 10_000)
      ran = 0
      current = now
      while ran < max && (task = @heap.first) && task.at <= current
        pop
        next if task.cancelled?

        ran += 1
        execute(task)
        next unless task.repeating? && !task.cancelled?

        task.at += task.interval
        task.at = current + task.interval if task.at <= current
        push(task)
      end
      ran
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

    def push(task)
      task.seq = (@seq += 1)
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
