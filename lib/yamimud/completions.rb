# frozen_string_literal: true

module YamiMUD
  # Hand-off from background threads to the game loop. Background work posts
  # a callback here; a byte on a self-pipe wakes IO.select; the loop runs the
  # callbacks. All world mutations therefore stay on the loop thread.
  class Completions
    SLOW_MS = 25

    def initialize
      @queue = Queue.new
      @r, @w = IO.pipe
    end

    def io = @r
    def pending? = !@queue.empty?

    def push(callback, *args)
      return unless callback

      @queue << [callback, args]
      begin
        @w.write_nonblock("!")
      rescue IO::WaitWritable, IOError
        nil # pipe full: a wake-up is already pending
      end
    end

    def drain
      begin
        @r.read_nonblock(65_536)
      rescue IO::WaitReadable, EOFError, IOError
        nil
      end
      ran = 0
      until @queue.empty?
        callback, args = @queue.pop
        ran += 1
        begin
          t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          callback.call(*args)
          ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
          Log.warn(format("slow completion callback %.1fms at %s", ms, callback.source_location&.join(":"))) if ms > SLOW_MS
        rescue StandardError, ScriptError => e
          Log.exception(e, "completion callback")
        end
      end
      ran
    end

    def close
      [@r, @w].each do |io|
        io.close
      rescue IOError
        nil
      end
    end
  end
end
