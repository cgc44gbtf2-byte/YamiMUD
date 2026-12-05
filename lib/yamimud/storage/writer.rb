# frozen_string_literal: true

module YamiMUD
  # Background I/O thread. Jobs (journalled commits, backups, metric dumps)
  # run strictly in submission order on one thread, so disk writes and fsyncs
  # never stall the game loop while ordering stays deterministic. Results go
  # back to the game loop through Completions.
  class Writer
    Job = Struct.new(:label, :work, :callback, :cleanup, :queued_at, keyword_init: true)

    def initialize(completions:, metrics: Metrics.new)
      @completions = completions
      @metrics = metrics
      @jobs = Queue.new
      @idle = ConditionVariable.new
      @lock = Mutex.new
      @busy = 0
      @thread = nil
      @stopping = false
    end

    def start
      @thread = Thread.new { run }
      @thread.name = "yamimud-writer"
      @thread.report_on_exception = false
      self
    end

    def alive? = @thread&.alive?
    def queue_depth = @lock.synchronize { @busy }

    def enqueue(label:, callback: nil, cleanup: nil, &work)
      ensure_alive
      @lock.synchronize { @busy += 1 }
      @jobs << Job.new(label: label, work: work, callback: callback, cleanup: cleanup,
                       queued_at: Process.clock_gettime(Process::CLOCK_MONOTONIC))
    end

    # Blocks until every queued job has finished (callbacks run on the next
    # Completions#drain). Returns true if the queue emptied in time.
    def flush(timeout = 30)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      @lock.synchronize do
        while @busy.positive?
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0

          @idle.wait(@lock, remaining)
        end
      end
      queue_depth.zero?
    end

    def stop(timeout = 30)
      flush(timeout)
      @stopping = true
      @jobs << :stop
      @thread&.join(5)
    end

    private

    def ensure_alive
      return if @thread.nil? || @thread.alive? || @stopping

      Log.error("writer thread died; restarting")
      start
    end

    def run
      loop do
        job = @jobs.pop
        break if job == :stop

        error = nil
        @metrics.observe("writer.queue_wait_ms", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - job.queued_at) * 1000.0)
        begin
          Faults.check!(:writer_job, label: job.label)
          @metrics.time("writer.job_ms") { job.work.call }
        rescue StandardError, ScriptError => e
          error = e
          Log.error("background #{job.label} failed: #{e.class}: #{e.message}")
        ensure
          begin
            job.cleanup&.call
          rescue StandardError
            nil
          end
        end
        @completions.push(job.callback, error)
        @lock.synchronize do
          @busy -= 1
          @idle.broadcast if @busy.zero?
        end
      end
    end
  end
end
