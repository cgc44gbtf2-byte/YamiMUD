# frozen_string_literal: true

# Headless combat simulation throughput (0.14.0): the live combat code in
# isolated sandboxes on a virtual clock, no network, no saving.
#
#   ruby bench/combat_sim.rb [--battles 10000] [--procs 2] [--scenario equal_duel] [--out FILE]
#
# Battles are split over --procs forked processes (each its own sandbox,
# seeds seed+offset .. so the union is the same set of battles whatever the
# split); the parent adds the reports up. Measured: wall time, battles and
# strikes per second, per-process CPU, peak RSS, and the merged results
# (win rates with Wilson intervals), which do not depend on --procs.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "etc"
require "yamimud"

opts = { battles: 10_000, procs: Etc.nprocessors, scenario: "equal_duel", seed: 1, out: nil }
OptionParser.new do |o|
  o.on("--battles N", Integer) { |v| opts[:battles] = v }
  o.on("--procs N", Integer) { |v| opts[:procs] = v }
  o.on("--scenario ID") { |v| opts[:scenario] = v }
  o.on("--seed N", Integer) { |v| opts[:seed] = v }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def rss_mb = (File.read("/proc/self/status")[/VmHWM:\s+(\d+)/, 1].to_i / 1024.0).round(1)

t0 = now
n = opts[:battles]
per = Array.new(opts[:procs]) { |i| (n / opts[:procs]) + (i < n % opts[:procs] ? 1 : 0) }
offsets = per.each_with_index.map { |_, i| per.first(i).sum }
children = per.each_with_index.map do |count, i|
  rd, wr = IO.pipe
  pid = fork do
    rd.close
    c0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    t1 = now
    r = YamiMUD::Combat::Simulation::Runner.new(nil)
    boot = now - t1
    t2 = now
    # Chunks, so the per-battle list of a long run stays small in memory.
    reps = []
    done = 0
    while done < count
      k = [count - done, 5000].min
      reps << r.run(opts[:scenario], battles: k, seed: opts[:seed] + offsets[i] + done)
      done += k
    end
    out = { "reports" => reps, "boot_s" => boot.round(2), "run_s" => (now - t2).round(2),
            "cpu_s" => (Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - c0).round(2), "peak_rss_mb" => rss_mb }
    r.close
    wr.write(JSON.generate(out))
    wr.close
    exit!(0)
  end
  wr.close
  [pid, rd]
end
parts = children.map do |pid, rd|
  data = JSON.parse(rd.read)
  Process.wait(pid)
  data
end
wall = now - t0
reps = parts.flat_map { |p| p["reports"] }
names = reps.first["sides"].keys
total = reps.sum { |r| r["battles"] }
draws = reps.sum { |r| r["draws"] }
sides = names.to_h do |name|
  wins = reps.sum { |r| r["sides"][name]["wins"] }
  attacks = reps.sum { |r| r["sides"][name]["attacks"] }
  hits = reps.sum { |r| (r["sides"][name]["hit_rate"] * r["sides"][name]["attacks"]).round }
  [name, { "wins" => wins, "win_rate" => (wins.to_f / total).round(4), "win_ci" => YamiMUD::Combat::Formulas.wilson(wins, total),
           "attacks" => attacks, "hit_rate" => attacks.zero? ? 0 : (hits.to_f / attacks).round(4) }]
end
strikes = sides.values.sum { |s| s["attacks"] }
sim_seconds = reps.sum { |r| r["avg_duration"] * r["battles"] }
result = {
  "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "scenario" => opts[:scenario],
  "battles" => total, "procs" => opts[:procs], "wall_s" => wall.round(2),
  "battles_per_s" => (total / wall).round(1), "strikes_per_s" => (strikes / wall).round(0),
  "simulated_combat_seconds" => sim_seconds.round(0), "speedup_vs_real_time" => (sim_seconds / wall).round(0),
  "per_process" => parts.map { |p| p.except("reports") },
  "draws" => draws, "draw_rate" => (draws.to_f / total).round(4), "sides" => sides
}
puts JSON.pretty_generate(result)
File.write(opts[:out], JSON.pretty_generate(result)) if opts[:out]
