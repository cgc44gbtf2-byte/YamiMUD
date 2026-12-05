# frozen_string_literal: true

module YamiMUD
  # Thread-safe engine metrics: counters, gauges (sampled on read) and
  # latency histograms (bounded reservoir of recent samples).
  #
  #   metrics.increment("commands.executed")
  #   metrics.time("storage.commit") { ... }
  #   metrics.gauge("connections") { server.connections.size }
  #   metrics.snapshot  # => Hash, JSON-safe
  class Metrics
    # Recent samples with percentile summaries.
    class Histogram
      def initialize(size)
        @size = size
        @samples = []
        @times = [] # monotonic time of each sample, for windowed summaries
        @count = 0
        @sum = 0.0
        @max = 0.0
        @pos = 0
      end

      def record(value)
        v = value.to_f
        @count += 1
        @sum += v
        @max = v if v > @max
        t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if @samples.size < @size
          @samples << v
          @times << t
        else
          @samples[@pos] = v
          @times[@pos] = t
          @pos = (@pos + 1) % @size
        end
      end

      # window: only samples from the last `window` seconds (within the
      # reservoir); "count" is then the number of samples in the window.
      def summary(window: nil)
        return { "count" => 0 } if @count.zero?
        return windowed(window) if window

        sorted = @samples.sort
        pct = ->(p) { sorted[[(p * sorted.size).ceil - 1, 0].max].round(3) }
        { "count" => @count, "mean" => (@sum / @count).round(3), "p50" => pct.(0.5), "p95" => pct.(0.95),
          "p99" => pct.(0.99), "max" => @max.round(3), "recent_max" => sorted.last.round(3) }
      end

      def windowed(window)
        cutoff = Process.clock_gettime(Process::CLOCK_MONOTONIC) - window
        sorted = @samples.each_index.filter_map { |i| @samples[i] if @times[i] >= cutoff }.sort
        return { "count" => 0, "window_s" => window } if sorted.empty?

        pct = ->(p) { sorted[[(p * sorted.size).ceil - 1, 0].max].round(3) }
        { "count" => sorted.size, "window_s" => window, "mean" => (sorted.sum / sorted.size).round(3),
          "p50" => pct.(0.5), "p95" => pct.(0.95), "p99" => pct.(0.99), "max" => sorted.last.round(3) }
      end
    end

    def initialize(reservoir: 2048)
      @reservoir = reservoir
      @mutex = Mutex.new
      @counters = Hash.new(0)
      @histograms = {}
      @gauges = {}
      @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def increment(name, by = 1)
      @mutex.synchronize { @counters[name] += by }
    end

    def count(name) = @mutex.synchronize { @counters[name] }

    # Records a value (milliseconds for latencies).
    def observe(name, value)
      @mutex.synchronize { (@histograms[name] ||= Histogram.new(@reservoir)).record(value) }
    end

    # Times the block in milliseconds; returns the block's value.
    def time(name)
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
    ensure
      observe(name, (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0) if t0
    end

    def gauge(name, &block)
      @mutex.synchronize { @gauges[name] = block }
    end

    def histogram(name) = @mutex.synchronize { @histograms[name]&.summary }

    def snapshot(window: nil)
      gauges = @mutex.synchronize { @gauges.dup }
      values = gauges.transform_values do |g|
        g.call
      rescue StandardError => e
        "error: #{e.class}"
      end
      @mutex.synchronize do
        {
          "uptime_s" => (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started).round(1),
          "counters" => @counters.dup,
          "gauges" => values,
          "latency_ms" => @histograms.transform_values { |h| h.summary(window: window) }
        }
      end
    end

    PAGE_KB = (Etc.sysconf(Etc::SC_PAGESIZE) rescue 4096) / 1024 # rubocop:disable Style/RescueModifier
    RSS_CACHE_SECONDS = 0.05

    # Resident memory in KiB (Linux /proc; nil elsewhere). Read from the
    # one-line /proc/self/statm and cached for 50 ms: script sections take a
    # baseline on every command, and memory budgets are hundreds of MB.
    def self.rss_kb(fresh: false)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return @rss_kb if !fresh && @rss_at && now - @rss_at < RSS_CACHE_SECONDS

      @rss_at = now
      @rss_kb = File.read("/proc/self/statm").split(" ", 3)[1].to_i * PAGE_KB
    rescue SystemCallError
      @rss_kb = nil
    end

    # A process-wide default for code without an engine reference.
    def self.global = (@global ||= new)

    class << self
      attr_writer :global
    end
  end
end
