# frozen_string_literal: true

# Where the game loop's CPU goes, by name (0.28.0): CPU time per command
# verb, per event handler (event and owner) and per scheduled task, measured
# inside the real server. Loaded by `bench/load.rb --timing FILE`
# (RUBYOPT=-r...); reset by SIGUSR2 at the start of the measurement window,
# written at SIGUSR1 (the end of it).
#
#   YAMIMUD_TIMING_OUT   output file (required)
#
# Nested work is counted where it happens and in what contains it: an
# event handler's time is inside the command that published the event, so
# the sections add up to more than the total. "self" columns are the work
# not inside a nested timed section.

module YamiTiming
  OUT = ENV.fetch("YAMIMUD_TIMING_OUT")
  CLOCK = Process::CLOCK_THREAD_CPUTIME_ID
  @pid = Process.pid
  @stats = Hash.new { |h, k| h[k] = [0, 0.0, 0.0] } # count, total s, self s
  @stack = []
  @since = Process.clock_gettime(CLOCK)

  class << self
    def measure(key)
      return yield unless Thread.current == Thread.main

      t0 = Process.clock_gettime(CLOCK)
      @stack << 0.0
      begin
        yield
      ensure
        dt = Process.clock_gettime(CLOCK) - t0
        nested = @stack.pop
        @stack[-1] += dt unless @stack.empty?
        s = @stats[key]
        s[0] += 1
        s[1] += dt
        s[2] += dt - nested
      end
    end

    def reset!
      @stats.clear
      @since = Process.clock_gettime(CLOCK)
      @tasks0 = task_cpu
    end

    # CPU seconds per OS thread of this process, by thread name (Linux).
    def task_cpu
      tick = 100.0
      Dir["/proc/self/task/*"].to_h do |d|
        stat = File.read("#{d}/stat")
        comm = stat[/\((.*)\)/, 1]
        f = stat.sub(/.*\) /, "").split
        ["#{comm} (#{File.basename(d)})", (f[11].to_i + f[12].to_i) / tick]
      end
    rescue StandardError
      {}
    end

    def report
      return unless Process.pid == @pid

      total = Process.clock_gettime(CLOCK) - @since
      t1 = task_cpu
      threads = t1.map { |k, v| [k, v - (@tasks0 || {}).fetch(k, 0.0)] }.select { |_, v| v > 0.005 }.sort_by { -_2 }
      lines = [format("main thread CPU in the window: %.3f s", total),
               "threads (CPU s in the window): " + threads.map { |k, v| format("%s %.2f", k, v) }.join(", "), "",
               format("%-64s %8s %10s %9s %10s %7s", "section", "count", "total ms", "self ms", "µs each", "% cpu")]
      @stats.sort_by { -_2[2] }.first(80).each do |k, (n, t, own)|
        lines << format("%-64s %8d %10.1f %9.1f %10.1f %6.1f%%", k[0, 64], n, t * 1000, own * 1000, t * 1e6 / n, 100 * own / [total, 1e-9].max)
      end
      File.write(OUT, lines.join("\n") + "\n")
    end
  end

  module Bus
    private

    # (an owner may be a system object: its class, never its inspect, which
    # can dump the whole engine)
    def deliver(sub, event)
      o = sub.owner
      who = o.is_a?(Symbol) || o.is_a?(String) || o.nil? ? o.inspect : o.class.name
      YamiTiming.measure("event #{event.name} (#{who})") { super }
    end
  end

  module Sched
    private

    def execute(task) = YamiTiming.measure("task #{task.label.to_s.sub(/[#:]?\d+\z/, '')}") { super }
  end

  module Disp
    def execute(ctx) = YamiTiming.measure("command #{ctx.command&.name || ctx.verb}") { super }
  end

  module Loop
    private

    def loop_once = YamiTiming.measure("loop iteration") { super }
  end

  def self.install
    YamiMUD::EventBus.prepend(Bus)
    YamiMUD::Scheduler.prepend(Sched)
    YamiMUD::Commands::Dispatcher.prepend(Disp)
  end

  Signal.trap("USR2") { reset! }
  Signal.trap("USR1") { report }
end

require File.expand_path("../lib/yamimud", __dir__) # (the server's own require of it is then a no-op)
YamiTiming.install
