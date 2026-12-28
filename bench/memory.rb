# frozen_string_literal: true

# What each hot path allocates and what stays behind (1.0.30), with
# memory_profiler; without the gem, the totals from Ruby's own counters.
# Separate from any server: see bench/profiling/scenarios.rb.
#
#   bundle exec rake bench:memory                        # a line for each scenario
#   bundle exec rake "bench:memory[npc_spawning]"        # one, with where it allocates
#   ruby bench/memory.rb --soak 20000 combat             # does it grow over a long run?
#
# Objects still there after one run are often caches filling; a leak is
# what keeps growing in --soak.
require_relative "profiling/scenarios"
require "optparse"

opts = { times: 100, soak: nil, top: 12 }
OptionParser.new do |o|
  o.banner = "ruby bench/memory.rb [scenario ...] [options]"
  o.on("--times N", Integer, "units measured (100)") { |v| opts[:times] = v }
  o.on("--soak N", Integer, "run N units and show memory as it goes") { |v| opts[:soak] = v }
  o.on("--top N", Integer, "places listed (12)") { |v| opts[:top] = v }
  o.on("--list", "name the scenarios") { BenchScenarios::UNITS.each { |k, v| puts format("%-16s %s", k, v) }; exit }
end.parse!

gem_there = YamiMUD::OptionalGem.available?("memory_profiler")
live = lambda do
  3.times { GC.start(full_mark: true, immediate_sweep: true) }
  GC.stat(:heap_live_slots)
end
BenchScenarios.open do |s|
  wanted = ARGV.empty? ? s.names : ARGV.flat_map { |a| a.split(/[\s,]+/) }
  wanted.each do |name|
    unit = s.prepare(name)
    n = name == "content_loading" ? 1 : opts[:times]
    [n, 20].min.times { unit.call } # (caches filled first)
    if opts[:soak]
      step = [opts[:soak] / 10, 1].max
      s.settle
      first = live.call
      puts "#{name}: #{opts[:soak]} units"
      10.times do |i|
        step.times do |k|
          unit.call
          s.tick if (k % 5).zero? # (as a server's clock would)
        end
        s.settle
        now = live.call
        puts format("  %8d units  %10d live objects  %+9d  %7.1f MB", (i + 1) * step, now, now - first, YamiMUD::Metrics.rss_kb(fresh: true).to_i / 1024.0)
      end
      next
    end
    if gem_there
      r = MemoryProfiler.report(top: opts[:top]) { n.times { unit.call } }
      puts format("%-16s %9.1f objects  %10.1f bytes  %7.2f kept  per unit", name, r.total_allocated.fdiv(n), r.total_allocated_memsize.fdiv(n), r.total_retained.fdiv(n))
      if wanted.size == 1
        [["Allocated, by place", r.allocated_objects_by_location], ["Kept, by place", r.retained_objects_by_location]].each do |title, rows|
          puts "", title
          rows.first(opts[:top]).each { |h| puts format("  %9d  %s", h[:count], h[:data].to_s.sub("#{YamiMUD::ROOT}/", "")) }
        end
      end
    else
      before_live = live.call
      a = GC.stat(:total_allocated_objects)
      n.times { unit.call }
      made = GC.stat(:total_allocated_objects) - a
      puts format("%-16s %9.1f objects  %7.2f kept  per unit", name, made.fdiv(n), (live.call - before_live).fdiv(n))
    end
  end
end
puts "Measured with #{gem_there ? "memory_profiler #{MemoryProfiler::VERSION}" : "Ruby's own counters (memory_profiler is not installed)"}, Ruby #{RUBY_VERSION}, YamiMUD #{YamiMUD::VERSION}."
