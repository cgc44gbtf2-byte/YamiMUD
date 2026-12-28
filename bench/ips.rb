# frozen_string_literal: true

# Iterations per second of the engine's hot paths (1.0.30), with
# benchmark-ips; without the gem, a plain loop of the standard library's
# (and it says so). Separate from any server: see bench/profiling/scenarios.rb.
#
#   bundle exec rake bench:ips                     # everything (about 2 minutes)
#   bundle exec rake "bench:ips[combat gmcp]"      # some of it
#   ruby bench/ips.rb --save bench/results/ips-1.0.30.json
#   ruby bench/ips.rb --compare bench/results/ips-1.0.30.json   # what changed since
#
# Compare only runs of one machine and one Ruby: a file says which it was.
require_relative "profiling/scenarios"
require "optparse"
require "etc"

opts = { time: 3.0, warmup: 1.0, tolerance: 15 }
OptionParser.new do |o|
  o.banner = "ruby bench/ips.rb [scenario ...] [options]"
  o.on("--time S", Float, "seconds per scenario (3)") { |v| opts[:time] = v }
  o.on("--warmup S", Float, "seconds before it (1)") { |v| opts[:warmup] = v }
  o.on("--save FILE", "write the results") { |v| opts[:save] = v }
  o.on("--compare FILE", "show each result against that file's") { |v| opts[:compare] = v }
  o.on("--tolerance PCT", Float, "differences this small are noise (15)") { |v| opts[:tolerance] = v }
  o.on("--list", "name the scenarios") { BenchScenarios::UNITS.each { |k, v| puts format("%-16s %s", k, v) }; exit }
end.parse!

gem_there = YamiMUD::OptionalGem.available?("benchmark/ips")
clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
results = {}
BenchScenarios.open do |s|
  wanted = ARGV.empty? ? s.names : ARGV.flat_map { |a| a.split(/[\s,]+/) }
  wanted.each do |name|
    unit = s.prepare(name)
    unit.call
    GC.start
    if gem_there
      rep = Benchmark.ips(quiet: true) do |x|
        x.config(time: opts[:time], warmup: opts[:warmup])
        x.report(name, &unit)
      end
      e = rep.entries.first
      ips = e.ips
      err = e.error_percentage
    else
      t = clock.call
      unit.call while clock.call - t < opts[:warmup]
      rates = Array.new(5) do
        n = 0
        t = clock.call
        begin
          unit.call
          n += 1
        end while clock.call - t < opts[:time] / 5
        n / (clock.call - t)
      end
      ips = rates.sum / rates.size
      err = Math.sqrt(rates.sum { |r| (r - ips)**2 } / rates.size) / ips * 100
    end
    results[name] = { "ips" => ips.round(2), "error_pct" => err.round(1), "us" => (1e6 / ips).round(1) }
    puts format("%-16s %12.1f/s  ±%4.1f%%  %11.1f µs  %s", name, ips, err, 1e6 / ips, BenchScenarios::UNITS[name])
  end
end
puts "Measured with #{gem_there ? "benchmark-ips #{Benchmark::IPS::VERSION}" : 'a plain loop (benchmark-ips is not installed)'}, Ruby #{RUBY_VERSION}, YamiMUD #{YamiMUD::VERSION}."

run = { "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "tool" => gem_there ? "benchmark-ips" : "loop", "cpus" => Etc.nprocessors,
        "machine" => File.exist?("/proc/cpuinfo") ? File.read("/proc/cpuinfo")[/model name\s*:\s*(.*)/, 1] : RUBY_PLATFORM, "results" => results }
if opts[:compare]
  was = JSON.parse(File.read(opts[:compare]))
  puts "", "Against #{was['version']} (#{File.basename(opts[:compare])}):"
  %w[ruby machine tool].each { |k| puts "  note: another #{k} (#{was[k]}, now #{run[k]}): the numbers don't compare" unless was[k] == run[k] }
  results.each do |name, r|
    b = was.dig("results", name, "ips") or next puts(format("  %-16s new", name))
    pct = (r["ips"] / b - 1) * 100
    word = pct.abs <= opts[:tolerance] ? "about the same" : (pct.positive? ? "faster" : "SLOWER")
    puts format("  %-16s %+7.1f%%  %s", name, pct, word)
  end
end
if opts[:save]
  File.write(opts[:save], "#{JSON.pretty_generate(run)}\n")
  puts "Written to #{opts[:save]}."
end
