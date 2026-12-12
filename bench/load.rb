# frozen_string_literal: true

# Capacity benchmark: starts a real server (bin/yamimud, production
# settings: fsync, durable acknowledgement, sandbox) on a generated 20x20
# grid, then steps through player counts and measures, at each level:
#
#   - command round trip as players see it (p50/p95/p99/max),
#   - the game loop's work per iteration (p50/p99, from /metrics.json),
#   - server CPU (all threads) and the driver's own CPU,
#   - resident memory per player.
#
#   ruby bench/load.rb [--levels 100,250,500,1000] [--seconds 20] [--interval 3]
#
# Each simulated player sends a command every `interval` seconds (jittered
# 0.5x-1.5x): 60% moves, 25% looks, 15% room says. 3 s is a busy player;
# real MUD players average far less.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "yaml"
require "tmpdir"
require "net/http"
require "rbconfig"
require "yamimud"
require_relative "load_driver"

opts = { levels: [100, 250, 500, 1000], seconds: 20, interval: 3.0, out: nil }
OptionParser.new do |o|
  o.on("--levels LIST", Array) { |v| opts[:levels] = v.map(&:to_i) }
  o.on("--seconds N", Float) { |v| opts[:seconds] = v }
  o.on("--interval S", Float) { |v| opts[:interval] = v }
  o.on("--out FILE") { |v| opts[:out] = v }
  o.on("--phases", "Also print per-phase loop timings") { opts[:phases] = true }
  o.on("--profile FILE", "CPU-sample the server during the last level; write the report to FILE") { |v| opts[:profile] = v }
  o.on("--crowded", "Worst case: everyone stays in one room (no scatter)") { opts[:crowded] = true }
  o.on("--timing FILE", "CPU per command, event handler and scheduled task during the last level (bench/handler_timing.rb)") { |v| opts[:timing] = v }
  o.on("--gmcp", "Clients accept GMCP, as Mudlet does (default: plain telnet)") { opts[:gmcp] = true }
  o.on("--full", "Every content pack loaded too (combat, economy, vehicles, appearance, effects, companions...)") { opts[:full] = true }
end.parse!

root = Dir.mktmpdir("yamimud-load")
FileUtils.mkdir_p(File.join(root, "content"))
start = YamiBench.write_grid_pack(File.join(root, "content"))
FULL_PACKS = %w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy companions].freeze
if opts[:full]
  FULL_PACKS.each { |pk| FileUtils.cp_r(File.join(YamiMUD::ROOT, "content", pk), File.join(root, "content")) }
end
free_port = -> { TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } } }
port = free_port.call
mport = free_port.call
max = opts[:levels].max
config = {
  "network" => { "host" => "127.0.0.1", "port" => port, "max_connections" => max + 50, "max_per_host" => max + 50,
                 "linkdead_timeout" => 600 },
  "security" => { "connections_per_minute" => 100_000, "ip_failure_limit" => 100_000, "scrypt_n" => 1024,
                  "min_password_length" => 6, "dev_first_account_owner" => true, "hash_workers" => 1 },
  "game" => { "content_packs" => (opts[:full] ? FULL_PACKS : []) + ["grid"], "start_room" => start },
  "metrics" => { "http" => { "enabled" => true, "port" => mport } },
  "logging" => { "file" => "server.log", "stdout" => false }
}
cfg_path = File.join(root, "yamimud.yml")
File.write(cfg_path, YAML.dump(config))
log = File.join(root, "stdout.log")
sample_out = File.join(root, "log", "samples.txt")
env = ENV.to_h.slice("YAMIMUD_PROFILE_ALLOC")
timing_out = File.join(root, "log", "timing.txt")
if opts[:timing]
  FileUtils.mkdir_p(File.dirname(timing_out))
  env.merge!("RUBYOPT" => "-r#{File.expand_path('handler_timing.rb', __dir__)}", "YAMIMUD_TIMING_OUT" => timing_out)
end
if opts[:profile]
  FileUtils.mkdir_p(File.dirname(sample_out))
  env.merge!("RUBYOPT" => "-r#{File.expand_path('sampler.rb', __dir__)}", "YAMIMUD_SAMPLE_OUT" => sample_out)
end
pid = Process.spawn(env, RbConfig.ruby, File.expand_path("../bin/yamimud", __dir__), "--config", cfg_path, "--root", root,
                    out: log, err: log)
at_exit do
  Process.kill("TERM", pid) rescue nil # rubocop:disable Style/RescueModifier
  Process.wait(pid) rescue nil # rubocop:disable Style/RescueModifier
  if opts[:profile] && File.exist?(sample_out)
    FileUtils.cp(sample_out, opts[:profile])
    puts "profile written to #{opts[:profile]}"
  end
  FileUtils.rm_rf(root)
end

deadline = Time.now + 30
begin
  TCPSocket.new("127.0.0.1", port).close
rescue Errno::ECONNREFUSED
  abort "server did not start: #{File.read(log)}" if Time.now > deadline
  sleep 0.1
  retry
end

ticks = Etc.respond_to?(:sysconf) ? Etc.sysconf(Etc::SC_CLK_TCK) : 100
server_cpu = lambda do
  f = File.read("/proc/#{pid}/stat").split(") ", 2).last.split
  (f[11].to_i + f[12].to_i).to_f / ticks
end
rss_mb = -> { File.foreach("/proc/#{pid}/status").find { |l| l.start_with?("VmRSS:") }.split[1].to_i / 1024.0 }
metrics = ->(window = nil) { JSON.parse(Net::HTTP.get(URI("http://127.0.0.1:#{mport}/metrics.json#{"?window=#{window.ceil}" if window}"))) }
self_cpu = -> { Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) }

baseline_rss = rss_mb.call
driver = YamiBench::Driver.new(host: "127.0.0.1", port: port, interval: opts[:interval], scatter: !opts[:crowded], gmcp: opts[:gmcp] == true)
results = []
puts "YamiMUD #{YamiMUD::VERSION} capacity benchmark - #{Etc.nprocessors} CPUs, Ruby #{RUBY_VERSION}, " \
     "#{opts[:seconds]}s per level, 1 command / #{opts[:interval]}s per player#{opts[:crowded] ? ', CROWDED (one room)' : ''}"
puts format("%-7s %9s %9s %9s %9s %9s %9s %10s %10s %9s %8s",
            "players", "rtt p50", "rtt p95", "rtt p99", "rtt max", "loop p50", "loop p99", "server cpu",
            "driver cpu", "rss MB", "KB/plyr") + format(" %8s %9s", "data MB", "journal")
opts[:levels].each do |level|
  driver.ramp_to(level)
  driver.run(3, measure: false) # settle
  Process.kill("USR2", pid) if opts[:profile] || opts[:timing] # sample only the measurement window
  cpu0 = server_cpu.call
  me0 = self_cpu.call
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  rtts = driver.run(opts[:seconds]).sort
  wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  if opts[:profile] || opts[:timing]
    Process.kill("USR1", pid)
    sleep 0.5
    FileUtils.cp(timing_out, opts[:timing]) if opts[:timing] && File.exist?(timing_out)
  end
  m = metrics.call(wall)
  loop_ms = m.dig("latency_ms", "loop.work_ms") || {}
  rss = rss_mb.call
  row = {
    "players" => level, "commands" => rtts.size, "commands_per_s" => (rtts.size / wall).round(1),
    "rtt_ms" => %w[0.5 0.95 0.99].to_h { |p| [p, (YamiBench.percentile(rtts, p.to_f) * 1000).round(1)] }
                                 .merge("max" => ((rtts.last || 0) * 1000).round(1)),
    "loop_work_ms" => { "p50" => loop_ms["p50"], "p99" => loop_ms["p99"], "max" => loop_ms["max"],
                        "iterations" => loop_ms["count"] },
    "ack_delay_ms" => m.dig("latency_ms", "durability.ack_delay_ms")&.slice("count", "p50", "p99"),
    "server_cpu_pct" => ((server_cpu.call - cpu0) / wall * 100).round(1),
    "driver_cpu_pct" => ((self_cpu.call - me0) / wall * 100).round(1),
    "rss_mb" => rss.round(1), "kb_per_player" => (((rss - baseline_rss) * 1024) / level).round(1),
    "data_mb" => (Dir.glob(File.join(root, "data", "**", "*")).sum { |f| File.file?(f) ? File.size(f) : 0 } / 1048576.0).round(2),
    "journal_kb" => (Dir.glob(File.join(root, "data", "**", "journal", "*")).sum { |f| File.file?(f) ? File.size(f) : 0 } / 1024.0).round(1),
    "lost_connections" => driver.lost_count, "logins_p95_s" => YamiBench.percentile(driver.login_times.sort, 0.95)&.round(3)
  }
  # The server's own slow-iteration warnings in this level's window: the
  # worst one says where a latency spike came from (server or driver).
  slog = File.join(root, "log", "server.log")
  slow = File.exist?(slog) ? File.readlines(slog, encoding: "utf-8").map(&:scrub).grep(/slow loop iteration|game loop stalled/) : []
  fresh = slow.drop(@slow_seen || 0)
  @slow_seen = slow.size
  worst = fresh.max_by { |l| l[/([0-9.]+)ms/, 1].to_f }
  row["slow_iterations"] = fresh.size
  row["worst_slow_iteration"] = worst&.strip&.sub(/\A\S+ \w+\s+/, "")
  results << row
  if opts[:phases]
    m["latency_ms"].select { |k, _| k.start_with?("loop.", "alloc.") }.each do |k, h|
      puts format("    %-22s n=%-6d p50 %7.2f  p99 %7.2f  max %7.2f", k, h["count"], h["p50"].to_f, h["p99"].to_f, h["max"].to_f)
    end
  end
  puts format("%-7d %7.1fms %7.1fms %7.1fms %7.1fms %7.2fms %7.2fms %9.1f%% %9.1f%% %9.1f %8.1f",
              level, row["rtt_ms"]["0.5"], row["rtt_ms"]["0.95"], row["rtt_ms"]["0.99"], row["rtt_ms"]["max"],
              loop_ms["p50"].to_f, loop_ms["p99"].to_f, row["server_cpu_pct"], row["driver_cpu_pct"],
              row["rss_mb"], row["kb_per_player"]) + format(" %8.2f %7.1fKB", row["data_mb"], row["journal_kb"])
  puts "        slow iterations: #{row['slow_iterations']}; worst: #{row['worst_slow_iteration']}" if row["worst_slow_iteration"]
end
puts "lost connections: #{driver.lost_count} #{driver.lost_reasons unless driver.lost_reasons.empty?}"
report = { "version" => YamiMUD::VERSION, "crowded" => opts[:crowded] == true, "full" => opts[:full] == true, "gmcp" => opts[:gmcp] == true, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "at" => Time.now.utc.iso8601,
           "interval_s" => opts[:interval], "seconds_per_level" => opts[:seconds], "baseline_rss_mb" => baseline_rss.round(1),
           "sandbox" => metrics.call.dig("gauges", "sandbox_active"), "levels" => results }
if opts[:out]
  File.write(opts[:out], JSON.pretty_generate(report))
  puts "wrote #{opts[:out]}"
end
driver.close_all
