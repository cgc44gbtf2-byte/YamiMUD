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

ALL_PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills
               skill_combat ascension companions parties notes extraction territory property warfare construction achievements].freeze

# -- validation on this machine (1.1.0, docs/DEVELOPMENT.md#validating-a-release) --------------------

desc "Everything a release must pass, on this machine: syntax, configuration, packs, references, the suite on both reactors, the archive"
task "validate", [:workers] => "validate:quick" do |_t, args|
  w = args[:workers] || ENV["TEST_WORKERS"]
  sh({ "YAMIMUD_TEST_SELECTOR" => nil }, RbConfig.ruby, "-S", "rake", "test:parallel[#{w}]")
  sh({ "YAMIMUD_TEST_SELECTOR" => "select" }, RbConfig.ruby, "-S", "rake", "test:parallel[#{w}]")
  Rake::Task["release"].invoke
  puts "Validated."
end

desc "The quick part of validate: syntax, configuration, every pack strictly, generated references up to date"
task "validate:quick" do
  ruby "contrib/validate/check_syntax.rb"
  ruby "bin/yamimud", "--check-config"
  ruby "bin/yamimud", "--check-content", "--strict"
  ruby "bin/yamimud", "--check-content=#{ALL_PACKS.join(',')}", "--strict"
  ruby "-Ilib", "-Itest", "test/unit/test_public_api.rb"
  ruby "-Ilib", "-Itest", "test/unit/test_docs.rb"
end

desc "The release archives, built and checked, in dist/ (nothing is sent anywhere)"
task "release" do
  ruby "contrib/validate/release_archive.rb", "dist"
end

desc "Regenerate docs/COMMANDS.md from the command registry"
task "docs:commands" do
  ruby "bin/gen-command-docs"
end

desc "Regenerate docs/reference/API_REFERENCE.md, docs/reference/CONFIGURATION.md and docs/INDEX.md"
task "docs:reference" do
  ruby "bin/gen-reference"
end

desc "Regenerate every generated document the repository keeps"
task docs: %w[docs:commands docs:reference]

# -- documentation as HTML (1.0.30, docs/DEVELOPMENT.md) -------------------------------------------
# Under docs/generated/, which is not kept in the repository and not in a
# release. No server is started, and no configuration or data is read.

# The Markdown documents that go with the public API pages: everything but
# the game's own (docs/games) and past reports.
PUBLIC_DOCS = FileList["README.md", "CHANGELOG.md", "docs/*.md", "docs/guides/*.md", "docs/reference/*.md"].exclude("docs/README.md", "docs/INDEX.md")

def rdoc!(out, title, main, files, kind: "public")
  require "rdoc"
  require_relative "contrib/docs/output_dir"
  DocsOutput.prepare!(out, kind: kind, root: __dir__)
  rm_rf out # (RDoc wants to make it itself; checked just now)
  RDoc::RDoc.new.document(["--quiet", "--op", out, "--title", title, "--main", main, *files])
  abort "RDoc made no index" unless File.file?(File.join(out, "index.html"))
  DocsOutput.mark!(out, kind)
  puts "#{out}/index.html"
rescue DocsOutput::Refused => e
  abort e.message
end

desc "The engine's classes, methods and guides as HTML, in docs/generated/api"
task "docs:api" do
  rdoc!("docs/generated/api", "YamiMUD API", "docs/ENGINE_API.md", ["lib", *PUBLIC_DOCS])
end

desc "The Ashen Dominion's own code as HTML, in docs/generated/private (not for publishing)"
task "docs:private" do
  rdoc!("docs/generated/private", "Ashen Dominion (private)", "docs/games/ASHEN_DOMINION.md", ["--exclude=\\.yml$", "content/ashen_dominion/lib", "docs/games/ASHEN_DOMINION.md"], kind: "private")
end

desc "The guides and references as a web site, in docs/generated/site (needs kramdown; rouge colours the code)"
task "docs:html" do
  sh({ "PRIVATE" => nil }, RbConfig.ruby, "bin/gen-docs-html")
end

desc "The same with the game's own document and past reports, in docs/generated/private-site (not for publishing)"
task "docs:private_html" do
  sh({ "PRIVATE" => "1" }, RbConfig.ruby, "bin/gen-docs-html")
end

desc "Every document: those the repository keeps, the API pages, and the site when kramdown is installed"
task "docs:all" => %w[docs docs:api] do
  if system(RbConfig.ruby, "-e", "require 'kramdown'", err: File::NULL)
    Rake::Task["docs:html"].invoke
  else
    puts "docs/generated/site: left out (kramdown is not installed: docs/DEVELOPMENT.md)"
  end
end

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
  files = FileList[*(ENV["FILES"] ? ENV["FILES"].split : ["test/unit/test_*.rb", "test/integration/test_*.rb"])].to_a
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
  if ENV["COVERAGE"]
    rm_rf "coverage"
  end
  pids = bins.each_with_index.reject { |b, _| b.empty? }.map do |b, i|
    log = "tmp/test-worker-#{i + 1}.log"
    script = WORKER_SCRIPT
    [i, log, Process.spawn({ "COVERAGE_WORKER" => (ENV["COVERAGE"] ? "worker #{i + 1}" : nil) }, RbConfig.ruby, "-Ilib", "-Itest", "-e", script, *b, out: log, err: [:child, :out])]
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
  args += ["--config", ENV["CONFIG"]] if ENV["CONFIG"] # (1.0.9: e.g. CONFIG=config/mygame.yml)
  ruby "bin/yamimud", *args
end

desc "Record the public surface in test/fixtures/api.json (docs/STABILITY.md)"
task "api:manifest" do
  ruby "bin/gen-api-manifest"
end

# -- development tools (1.0.30, docs/DEVELOPMENT.md) -----------------------------------------------

# FILES="test/unit/test_combat*.rb" narrows it. The report is made whether or
# not every test passed; a failure still fails the task. There is no minimum:
# the list at the end says where tests are thin.
desc "Test coverage of the suite (or FILES=...), in coverage/ (needs simplecov)"
task "test:coverage", [:workers] do |_t, args|
  require "json"
  env = { "COVERAGE" => "1", "FILES" => ENV["FILES"] }
  ok = system(env, RbConfig.ruby, "-S", "rake", "test:parallel[#{args[:workers] || ENV['TEST_WORKERS']}]")
  sh({ "COVERAGE" => "1", "COVERAGE_COLLATE" => "1" }, RbConfig.ruby, "bin/coverage-report")
  abort "some tests failed (the coverage above counts what ran)" unless ok
end

desc "Speed of the engine's hot paths, all or some: rake \"bench:ips[combat gmcp]\" (SAVE=file, COMPARE=file)"
task "bench:ips", [:scenarios] do |_t, args|
  extra = []
  extra += ["--save", ENV["SAVE"]] if ENV["SAVE"]
  extra += ["--compare", ENV["COMPARE"]] if ENV["COMPARE"]
  ruby "bench/ips.rb", *args[:scenarios].to_s.split, *extra
end

desc "Objects the hot paths make and keep, all or some: rake \"bench:memory[npc_spawning]\" (SOAK=20000 for a long run)"
task "bench:memory", [:scenarios] do |_t, args|
  ruby "bench/memory.rb", *args[:scenarios].to_s.split, *(ENV["SOAK"] ? ["--soak", ENV["SOAK"]] : [])
end

desc "Known vulnerabilities in the locked gems (needs bundler-audit and the internet; UPDATE=0 uses the list already here)"
task :audit do
  gems = ENV["BUNDLE_GEMFILE"] || "contrib/dev/Gemfile"
  abort "no #{gems}.lock: run bundle install first (docs/DEVELOPMENT.md)" unless File.file?("#{gems}.lock")
  # (lock file and .bundler-audit.yml are looked for in the folder it is given, not where bundler has them)
  cmd = ["bundle-audit", "check", File.dirname(gems), "--gemfile-lock", "#{File.basename(gems)}.lock", "--config", File.expand_path(".bundler-audit.yml")]
  cmd << "--update" unless ENV["UPDATE"] == "0"
  sh "bundle", "exec", *cmd do |ok, status|
    abort(status.exitstatus == 127 ? "bundler-audit is not installed: bundle install" : "see docs/DEVELOPMENT.md#auditing-gems for what to do") unless ok
  end
end
