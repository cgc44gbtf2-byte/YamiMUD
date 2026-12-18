# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/unit/test_*.rb", "test/integration/test_*.rb"]
  t.warning = false
end

Rake::TestTask.new("test:unit") do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/unit/test_*.rb"]
end

Rake::TestTask.new("test:integration") do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/integration/test_*.rb"]
end

desc "Start the server"
task :run do
  ruby "bin/yamimud"
end

task default: :test

desc "Regenerate docs/COMMANDS.md from the command registry"
task "docs:commands" do
  ruby "bin/gen-command-docs"
end

desc "Regenerate docs/reference/API_REFERENCE.md, docs/reference/CONFIGURATION.md and docs/INDEX.md"
task "docs:reference" do
  ruby "bin/gen-reference"
end

desc "Regenerate every generated document"
task docs: %w[docs:commands docs:reference]

# The same suite in several processes (0.28.0), one per CPU unless given:
# `rake test:parallel` or `rake test:parallel[4]`. Files are dealt out
# longest first, by test/timings.json (per-file seconds from a verbose run;
# `rake test:timings` refreshes it) or by size for a file not in it. Each
# worker's output goes to tmp/test-worker-N.log; the task fails if any
# worker does. YAMIMUD_TEST_SELECTOR and the other test settings pass
# through. `rake test` stays the reference run.
# A worker: requires its files (the arguments before "--"; what follows
# goes to Minitest), then runs only the test classes those files define.
# A test file may require another to reuse its classes, which would
# otherwise run that file's tests in two workers.
WORKER_SCRIPT = 'files, opts = ARGV.join("\u0000").split("\u0000--\u0000", 2).then { |a, b| [a.to_s.split("\u0000"), b.to_s.split("\u0000")] }; ' \
                'mine = files.map { |f| File.expand_path(f) }; files.each { |f| require File.expand_path(f) }; ARGV.replace(opts); ' \
                'Minitest::Runnable.runnables.select! { |k| (l = k.name && Object.const_source_location(k.name)&.first).nil? || mine.include?(File.expand_path(l)) }'

desc "Run the whole suite in parallel processes (default: one per CPU)"
task "test:parallel", [:workers] do |_t, args|
  require "etc"
  require "json"
  require "fileutils"
  files = FileList["test/unit/test_*.rb", "test/integration/test_*.rb"].to_a
  n = (args[:workers] || ENV["TEST_WORKERS"] || Etc.nprocessors).to_i.clamp(1, 32)
  known = File.exist?("test/timings.json") ? JSON.parse(File.read("test/timings.json")) : {}
  per_byte = known.empty? ? 1e-4 : known.sum { |f, s| s / [File.size?(f) || 1, 1].max } / known.size
  cost = ->(f) { known[f] || ((File.size?(f) || 0) * per_byte) }
  bins = Array.new(n) { [] }
  load = Array.new(n, 0.0)
  files.sort_by { |f| -cost.(f) }.each do |f|
    i = load.index(load.min)
    bins[i] << f
    load[i] += cost.(f)
  end
  FileUtils.mkdir_p("tmp")
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  pids = bins.each_with_index.reject { |b, _| b.empty? }.map do |b, i|
    log = "tmp/test-worker-#{i + 1}.log"
    script = WORKER_SCRIPT
    [i, log, Process.spawn(RbConfig.ruby, "-Ilib", "-Itest", "-e", script, *b, out: log, err: [:child, :out])]
  end
  failed = []
  pids.each do |i, log, pid|
    _, st = Process.wait2(pid)
    summary = File.readlines(log).grep(/\d+ runs, \d+ assertions/).last.to_s.strip
    puts format("worker %d (%d files, ~%.0f s expected): %s", i + 1, bins[i].size, load[i], summary.empty? ? "no summary (see #{log})" : summary)
    failed << log unless st.success?
  end
  puts format("wall time: %.1f s", Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0)
  abort "failed: see #{failed.join(', ')}" unless failed.empty?
end

desc "Refresh test/timings.json from a verbose run (used by test:parallel)"
task "test:timings" do
  require "json"
  log = "tmp/test-timings.log"
  FileUtils.mkdir_p("tmp")
  sh "#{RbConfig.ruby} -Ilib -Itest -e '#{WORKER_SCRIPT}' #{FileList['test/unit/test_*.rb', 'test/integration/test_*.rb'].join(' ')} -- -v > #{log} 2>&1" do |ok, _|
    warn "some tests failed; timings are still recorded" unless ok
  end
  times = Hash.new(0.0)
  File.foreach(log, encoding: "utf-8") { |l| (m = l.scrub.match(/^([A-Za-z0-9_:]+)#test_\w+ = ([0-9.]+) s/)) && times[m[1]] += m[2].to_f }
  where = {}
  FileList["test/unit/test_*.rb", "test/integration/test_*.rb"].each do |f|
    File.read(f, encoding: "utf-8").scan(/^class ([A-Za-z0-9_:]+)/).flatten.each { |c| where[c] = f }
  end
  per = Hash.new(0.0)
  times.each { |c, t| (f = where[c]) && per[f] += t }
  File.write("test/timings.json", JSON.pretty_generate(per.sort.to_h { |f, t| [f, t.round(2)] }) + "\n")
  puts "test/timings.json: #{per.size} files, #{per.values.sum.round(1)} s"
end

desc "Check the configured content packs (or PACKS=a,b) offline; STRICT=1 fails on warnings"
task "content:check" do
  args = ["--check-content"]
  args[0] = "--check-content=#{ENV['PACKS']}" if ENV["PACKS"]
  args << "--strict" if ENV["STRICT"]
  args += ["--config", ENV["CONFIG"]] if ENV["CONFIG"] # (1.0.9: e.g. CONFIG=config/ashen_dominion.yml, all 25 packs)
  ruby "bin/yamimud", *args
end

desc "Record the public surface in test/fixtures/api.json (docs/STABILITY.md)"
task "api:manifest" do
  ruby "bin/gen-api-manifest"
end

