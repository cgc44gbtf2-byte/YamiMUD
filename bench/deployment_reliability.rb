# frozen_string_literal: true

# Deployment reliability measurements (docs/reports/1.0.1-deployment-reliability.md):
#
#   ruby -Ilib -Itest bench/deployment_reliability.rb [FILES]
#
# With a data directory of FILES documents (default 20000, ~1 KB each):
#   - a consistent snapshot (Snapshot.capture!: hard links, on the writer)
#     against a full copy (what 1.0.0 did on the game loop for backups and
#     validation copies), and the verified copy made from the snapshot off
#     the loop (Snapshot.materialize!);
#   - the game loop's worst tick gap while a whole deployment is prepared
#     and activated in-process (snapshot, background preparation with the
#     verified backup, activation thread), against the same work done
#     synchronously on the loop.
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__), File.expand_path("../test", __dir__))
require "yamimud"
require "tmpdir"
require "minitest"
require "deployment_support"

include DeploymentSupport # rubocop:disable Style/MixinUsage

N = (ARGV[0] || 20_000).to_i
mono = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
ms = ->(t) { ((mono.() - t) * 1000).round(1) }
out = {}

Dir.mktmpdir("yamimud-bench") do |root|
  FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
  cfg = YamiMUD::Config.load(nil, root: root, overrides: deployment_config(root, "deployment" => { "require_tests" => false }))
  data = cfg.path_for("storage.data_dir")
  store = YamiMUD::Store.new(data, fsync: false)
  YamiMUD::Migrator.new(store).migrate!
  pad = "x" * 900
  (N / 500).times do |b|
    store.transaction { |tx| 500.times { |i| tx.write_json("bench/d#{b}-#{i}.json", { "n" => i, "pad" => pad }) } }
  end
  bytes = Dir.glob(File.join(data, "**", "*")).sum { |f| File.file?(f) ? File.size(f) : 0 }
  out["data"] = "#{N} documents, #{(bytes / 1_048_576.0).round(1)} MB"
  layout = YamiMUD::Deployment::Layout.new(cfg)
  layout.ensure_directories!

  t = mono.()
  snap = File.join(layout.snapshots_dir, "bench")
  rec = YamiMUD::Deployment::Snapshot.capture!(store, data, snap)
  out["snapshot capture (writer thread, hard links)"] = "#{ms.(t)} ms (#{rec['linked']} linked, #{rec['copied']} copied)"
  t = mono.()
  copy = File.join(root, "full-copy")
  FileUtils.cp_r(data, copy)
  out["full copy (1.0.0: on the game loop)"] = "#{ms.(t)} ms"
  t = mono.()
  m = YamiMUD::Deployment::Snapshot.materialize!(snap, File.join(root, "materialized"))
  out["verified copy from the snapshot (worker)"] = "#{ms.(t)} ms (#{m['ok'] ? 'consistent' : m['problems']})"
  YamiMUD::Deployment::Snapshot.remove!(snap)

  # A deployment prepared and activated while the loop runs.
  engine = YamiMUD::Engine.new(cfg).boot!
  dep = engine.deployment
  src = build_release(File.join(root, "src"), version: "1.0.2")
  id = dep.fetch(local_source: src, ref: "v1.0.2", by: "bench")["release_id"]
  dep.validate(release_id: id, by: "bench", run_tests: false)
  gaps = []
  last = mono.()
  probe = engine.scheduler.every(0.05, name: "probe") do
    now = mono.()
    gaps << now - last
    last = now
  end
  t = mono.()
  dep.apply(by: "bench", release_id: id, skip_exec: true)
  until (j = dep.journal.current) && j["state"] == "activated" && !dep.operations.busy?
    engine.completions.drain
    engine.scheduler.run_due
    sleep 0.01
    raise "deployment failed: #{dep.history(limit: 1).first&.dig('steps')&.last}" if j.nil? && mono.() - t > 5
    raise "timed out" if mono.() - t > 600
  end
  probe.cancel!
  out["background deployment (prepare + verified backup + activation)"] = "#{ms.(t)} ms wall; worst loop tick gap #{(gaps.max.to_f * 1000).round(1)} ms " \
                                                                        "(#{gaps.size} ticks of 50 ms)"
  bk = dep.journal.current["backup_verification"]
  out["backup verified"] = "#{bk['name']}: #{bk['files']} files, fsck errors #{bk['fsck_errors']}"
  engine.shutdown!

  # The same work, synchronously (what a blocking implementation costs the loop).
  t = mono.()
  b = YamiMUD::BackupManager.new(data_dir: data, backup_dir: cfg.path_for("storage.backup_dir"))
  name = File.basename(b.snapshot!("sync"))
  b.check(name)
  YamiMUD::Deployment::Manifest.digest(layout.release_path(id))
  out["same work blocking (copy + fsck + hash)"] = "#{ms.(t)} ms the loop would not tick"

  # Archive verification and extraction of this release (a worker's job).
  tar = File.join(root, "r.tar.gz")
  File.binwrite(tar, tar_dir(src))
  t = mono.()
  ex = YamiMUD::Deployment::Archive.new.extract!(tar, File.join(root, "ex"))
  out["archive verify + extract (#{ex['files']} files)"] = "#{ms.(t)} ms"
end

w = out.keys.map(&:size).max
out.each { |k, v| puts format("%-#{w}s  %s", k, v) }
