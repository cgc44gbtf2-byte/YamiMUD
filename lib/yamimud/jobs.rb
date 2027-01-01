# frozen_string_literal: true

module YamiMUD
  # Long engine work cut into slices on the game loop.
  #
  # A job is a Fiber run for a few milliseconds per loop iteration; its
  # code calls Jobs.checkpoint now and then, which hands control back to the
  # loop once the slice is used up. Players keep being served between
  # slices, so a job of half a second becomes ~100 slices of ~4 ms instead
  # of a half-second pause.
  #
  # Jobs run on the loop thread, so they may read the world freely; but the
  # world can change between slices. Jobs therefore only prepare (validate,
  # copy, serialise) and their `done` callback, which runs on the loop
  # outside the fiber in one go, makes the actual change after checking
  # that nothing it relied on moved. Code that calls Jobs.checkpoint outside
  # a job (tests, synchronous paths) simply runs to completion.
  class Jobs
    KEY = :yamimud_slice_deadline
    # Fiber-locals of the loop carried into each slice (output written by a
    # job is held for durable acknowledgement like any other).
    CARRIED = %i[yamimud_touched].freeze

    Job = Struct.new(:name, :fiber, :done, :started_at, :slices)

    # Yields to the loop if the current slice is used up (no-op outside a job).
    def self.checkpoint
      deadline = Thread.current[KEY]
      return unless deadline
      return if Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

      Thread.current[KEY], carried = Fiber.yield
      CARRIED.each_with_index { |k, i| Thread.current[k] = carried[i] }
    end

    def self.in_job? = !Thread.current[KEY].nil?

    attr_reader :slice_ms

    def initialize(slice_ms: 4, metrics: nil)
      @slice_ms = slice_ms.to_f.clamp(0.5, 100.0)
      @metrics = metrics
      @jobs = []
    end

    def pending? = !@jobs.empty?
    def size = @jobs.size
    def names = @jobs.map(&:name)

    # Starts `work` as a sliced job; `done.call(result, error)` runs on the
    # loop (outside the fiber) when it finishes or raises.
    def start(name, work:, done:)
      fiber = Fiber.new do |deadline, carried|
        Thread.current[KEY] = deadline
        CARRIED.each_with_index { |k, i| Thread.current[k] = carried[i] }
        work.call
      end
      @jobs << Job.new(name, fiber, done, now, 0)
      self
    end

    # Runs jobs (round robin) for up to one slice. Returns jobs finished.
    # (1.1.4: when the slice is used up the others wait for the next one, and
    # whoever ran first goes to the back. Before, every job got a turn each
    # time, so many at once held the loop far longer than a slice, and the
    # oldest got nearly all of it.)
    def run
      return 0 if @jobs.empty?

      deadline = now + (@slice_ms / 1000.0)
      finished = 0
      ran = 0
      @jobs.dup.each do |job|
        break if ran.positive? && now >= deadline

        ran += 1
        job.slices += 1
        result = error = nil
        begin
          result = job.fiber.resume(deadline, CARRIED.map { |k| Thread.current[k] })
        rescue StandardError, ScriptError => e
          error = e
        end
        next if error.nil? && job.fiber.alive?

        @jobs.delete(job)
        finished += 1
        @metrics&.observe("jobs.ms", (now - job.started_at) * 1000.0)
        @metrics&.observe("jobs.slices", job.slices)
        begin
          job.done.call(result, error)
        rescue StandardError => e
          Log.exception(e, "job #{job.name} completion")
        end
      end
      @jobs.rotate!(ran - finished) if ran > finished && ran - finished < @jobs.size
      finished
    end

    # Finishes every job now (shutdown, copyover): pauses, but loses nothing.
    def drain!
      run until @jobs.empty?
    end

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
