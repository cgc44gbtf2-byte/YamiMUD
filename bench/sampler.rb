# frozen_string_literal: true

# Minimal CPU sampling profiler with no gems: setitimer(ITIMER_PROF) through
# Fiddle delivers SIGPROF every `interval` of process CPU time; the handler
# records the main thread's stack. Loaded into the server by
# `bench/load.rb --profile` (RUBYOPT=-r...), written at exit.
#
#   YAMIMUD_SAMPLE_OUT   output file (required)
#   YAMIMUD_SAMPLE_US    interval in microseconds (default 1000)
#   YAMIMUD_SAMPLE_TOP   report depth (default 45)
#
# Output: self (top-of-stack) and inclusive counts per method, as text.
# Samples are taken at Ruby safe points, so time in C functions is
# attributed to the Ruby method that called them.

require "fiddle"

module YamiSampler
  OUT = ENV.fetch("YAMIMUD_SAMPLE_OUT")
  INTERVAL_US = Integer(ENV.fetch("YAMIMUD_SAMPLE_US", "1000"))
  TOP = Integer(ENV.fetch("YAMIMUD_SAMPLE_TOP", "45")) # lines in the SELF list (INCLUSIVE: 25 more)
  ITIMER_PROF = 2
  @self_counts = Hash.new(0)
  @incl_counts = Hash.new(0)
  @total = 0
  @enabled = false
  @pid = Process.pid # forked helpers inherit at_exit; only the server reports

  class << self
    attr_reader :total

    def label(loc)
      path = loc.path.to_s.sub(%r{.*/lib/yamimud/}, "").sub(%r{.*/lib/ruby/[^/]+/}, "ruby:")
      "#{loc.label} (#{path}:#{loc.lineno})"
    end

    def sample
      return unless @enabled

      target = (@loop_thread ||= Thread.list.find { |t| t.name == "yamimud-loop" }) || Thread.main
      locs = target.backtrace_locations(0, 60) or return
      locs = locs.drop_while { |l| l.path.to_s.end_with?("sampler.rb") }
      return if locs.empty?

      @total += 1
      @self_counts[label(locs.first)] += 1
      seen = {}
      locs.each do |l|
        k = "#{l.label} (#{l.path.to_s.sub(%r{.*/lib/yamimud/}, '')})"
        next if seen[k]

        seen[k] = true
        @incl_counts[k] += 1
      end
    end

    def start
      Signal.trap("PROF") { sample }
      setitimer = Fiddle::Function.new(Fiddle.dlopen(nil)["setitimer"],
                                       [Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
      sec, usec = INTERVAL_US.divmod(1_000_000)
      tv = [sec, usec, sec, usec].pack("q4")
      setitimer.call(ITIMER_PROF, Fiddle::Pointer.to_ptr(tv), nil)
      @enabled = true
    end

    # Samples only count from here (after boot / ramp-up).
    def reset!
      @self_counts.clear
      @incl_counts.clear
      @total = 0
    end

    def report
      return unless Process.pid == @pid

      @enabled = false
      lines = ["samples: #{@total} (every #{INTERVAL_US} us of CPU)", "", "SELF"]
      @self_counts.sort_by { -_2 }.first(TOP).each { |k, v| lines << format("%6.2f%% %6d  %s", 100.0 * v / [@total, 1].max, v, k) }
      lines += ["", "INCLUSIVE"]
      @incl_counts.sort_by { -_2 }.first(TOP + 25).each { |k, v| lines << format("%6.2f%% %6d  %s", 100.0 * v / [@total, 1].max, v, k) }
      File.write(OUT, lines.join("\n") + "\n")
    end
  end

  Signal.trap("USR2") { reset! } # the benchmark resets after ramp-up...
  Signal.trap("USR1") { report } # ...and asks for the report after the window
  at_exit { report if @enabled }
  start
end
