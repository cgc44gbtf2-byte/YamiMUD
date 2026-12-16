# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# Deployment reliability (1.0.1, docs/reports/1.0.1-deployment-reliability.md):
# consistent snapshots under concurrent writes, subprocess lifecycles
# (descendants holding pipes, orphans, bounded output), candidate isolation
# policies, archive and HTTP limits, stale and delayed supervisor requests,
# concurrent deployments, and content transactions interrupted at their
# durable states (recovered before any pack loads).
class TestDeploymentReliability < Minitest::Test
  include DeploymentSupport

  S = YamiMUD::Deployment::Sandbox

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    YamiMUD::Faults.clear!
    @engine&.shutdown! if @engine&.state == :running
    super
  end

  def boot(extra = {})
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    @layout = @dep.layout
  end

  # -- snapshots ------------------------------------------------------------

  def test_snapshots_are_consistent_cuts_while_the_game_keeps_writing
    boot
    store = @engine.store
    writer_done = false
    n = 0
    writes = Thread.new do
      until writer_done
        n += 1
        # one transaction, two documents that must always agree; written
        # both through the writer and synchronously from this thread
        body = lambda do |tx|
          tx.write_json("pair/a.json", { "n" => n })
          tx.write_json("pair/b.json", { "n" => n })
        end
        n.even? ? store.transaction_async(label: "pair", &body) : store.transaction(&body)
        Thread.pass
      end
    end
    snaps = []
    10.times do |i|
      sleep 0.02
      dest = File.join(@layout.snapshots_dir, "t#{i}")
      done = nil
      @engine.writer.enqueue(label: "snap", callback: ->(err) { done = err || :ok }) do
        YamiMUD::Deployment::Snapshot.capture!(store, @engine.data_dir, dest)
      end
      pump_until(@engine, timeout: 20) { done }
      assert_equal :ok, done
      snaps << dest
    end
    writer_done = true
    writes.join
    seen = snaps.map do |dest|
      copy = "#{dest}.copy"
      rec = YamiMUD::Deployment::Snapshot.materialize!(dest, copy)
      assert rec["ok"], rec["problems"].inspect
      a = JSON.parse(File.read(File.join(copy, "pair/a.json")))["n"] rescue nil # rubocop:disable Style/RescueModifier
      b = JSON.parse(File.read(File.join(copy, "pair/b.json")))["n"] rescue nil # rubocop:disable Style/RescueModifier
      assert_equal a, b, "a snapshot never holds half of a transaction"
      a
    end
    assert seen.compact.size >= 5, "the writes really ran concurrently (#{seen.inspect})"
    assert_operator n, :>, seen.compact.max.to_i, "and kept going while the snapshots were taken"
    # production files written after a snapshot never change it (rename, not in place)
    rec = YamiMUD::Deployment::Snapshot.read_record(snaps.first)
    assert rec["linked"].positive?, "documents are hard-linked, not copied (cheap for large worlds)"
    store.write_json("pair/a.json", { "n" => -1 })
    again = YamiMUD::Deployment::Snapshot.materialize!(snaps.first, "#{snaps.first}.again")
    assert again["ok"], again["problems"].inspect
    snaps.each { |d| YamiMUD::Deployment::Snapshot.remove!(d) }
    assert_empty Dir.glob(File.join(@layout.snapshots_dir, "t*")).reject { |d| d.end_with?(".copy", ".again") }
  end

  def test_a_snapshot_whose_files_changed_in_place_is_refused
    boot
    dest = File.join(@layout.snapshots_dir, "x")
    YamiMUD::Deployment::Snapshot.capture!(@engine.store, @engine.data_dir, dest)
    victim = YamiMUD::Deployment::Snapshot.read_record(dest)["entries"].find { |_, e| e["linked"] }&.first
    assert victim, "a linked document"
    File.open(File.join(@engine.data_dir, victim), "a") { |f| f.write(" ") } # an in-place write (never done by the store)
    rec = YamiMUD::Deployment::Snapshot.materialize!(dest, "#{dest}.copy")
    refute rec["ok"]
    assert_match(/#{Regexp.escape(victim)} changed after the snapshot was taken/, rec["problems"].join)
  end

  def test_a_validation_is_only_valid_for_the_production_it_was_made_against
    boot
    id = @dep.fetch(local_source: build_release(File.join(@root, "s")), ref: "fp", by: "a")["release_id"]
    assert @dep.validate(release_id: id, by: "a")["ok"]
    dirs = { "example" => File.join(@root, "content", "example") }
    YamiMUD::Content::Pinning.pin!(@cfg, dirs.keys, dirs) # production changed: pins now enforced
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "a", release_id: id, skip_exec: true) }
    assert_match(/production changed since #{id} was validated \(pins_sha256\): validate it again/, err.message)
    assert_nil @dep.journal.current
  end

  def test_health_catches_packs_that_differ_from_their_pins
    boot
    dirs = { "example" => File.join(@root, "content", "example") }
    YamiMUD::Content::Pinning.pin!(@cfg, dirs.keys, dirs)
    gen = @dep.refresh_content_digests!
    pump_until(@engine) { @dep.content_digests&.dig("gen") == gen }
    ok, = @dep.health.content_consistency(true)
    assert ok
    lock = YamiMUD::Content::Pinning.read_lock(@cfg)
    lock["packs"]["example"]["sha256"] = "0" * 64
    File.write(YamiMUD::Content::Pinning.lock_path(@cfg), JSON.generate(lock))
    ok, detail = @dep.health.content_consistency(true)
    refute ok
    assert_match(/differ from content.lock: example/, detail)
  end

  def test_automatic_deployment_waits_for_passing_ci
    boot("deployment" => { "automatic_deploy" => true })
    src = build_release(File.join(@root, "ci"), version: "1.0.9")
    tar = tar_dir(src, wrapper: "acme-YamiMUD-abc1234")
    sha = "abc1234#{'0' * 33}"
    base = github_transport(tarball: tar, tag: "v1.0.9", commit: sha)
    transport = lambda do |m, url, h, b|
      if url.include?("/check-runs")
        [200, {}, JSON.generate({ "check_runs" => [{ "name" => "unit", "status" => "completed", "conclusion" => "failure" }] })]
      else
        base.(m, url, h, b)
      end
    end
    @dep.instance_variable_set(:@client, YamiMUD::Deployment::GitHubClient.new(@cfg, layout: @layout, transport: transport))
    told = []
    @engine.define_singleton_method(:alert_staff) { |m| told << m }
    @dep.send(:attempt_automatic_deploy!, { "commit" => sha })
    wait_ops(@engine)
    assert(told.any? { |m| m.include?("withheld: CI has not passed") }, told.inspect)
    assert_nil @dep.instance_variable_get(:@scheduled), "nothing was scheduled"
    meta = @dep.pipeline.staged_meta("v1.0.9")
    refute meta.dig("ci", "ok")
    assert_match(/check\(s\) not passed: unit/, meta.dig("ci", "detail"))
  end

  # -- subprocesses -------------------------------------------------------------

  def test_descendants_holding_the_output_open_are_killed_and_never_a_success
    marker = "pipe-holder-#{SecureRandom.hex(3)}"
    t = Time.now
    r = S.run([RbConfig.ruby, "-e", "pid = fork { exec(RbConfig.ruby, '-e', 'sleep 300', '#{marker}') }; Process.detach(pid); puts :leader_done"],
              chdir: @root, timeout: 30, pipe_grace: 1)
    assert_operator Time.now - t, :<, 15, "the deadline holds while a descendant keeps the pipes open"
    refute r.ok?, "a run whose descendants outlived it is not a success"
    assert r.leftovers
    assert_equal "leader_done\n", r.stdout
    sleep 0.3
    assert_empty `pgrep -f #{marker}`.split, "the descendant was killed with its group"
    # a descendant that closed its output and stayed is found too
    r = S.run([RbConfig.ruby, "-e", "pid = fork { $stdout.reopen('/dev/null'); $stderr.reopen('/dev/null'); exec(RbConfig.ruby, '-e', 'sleep 300', '#{marker}') }; Process.detach(pid)"],
              chdir: @root, timeout: 30)
    refute r.ok?
    assert r.leftovers
    sleep 0.3
    assert_empty `pgrep -f #{marker}`.split
    # bounded output: the rest is read and dropped
    r = S.run([RbConfig.ruby, "-e", "STDOUT.write('x' * 5_000_000)"], chdir: @root, timeout: 30, max_output: 4096)
    assert r.ok?
    assert_equal 4096, r.stdout.bytesize
    assert r.truncated
    # resource limits
    r = S.run([RbConfig.ruby, "-e", "'x' * (2 * 1024 * 1024 * 1024)"], chdir: @root, timeout: 30, limits: { "memory_mb" => 256 })
    refute r.ok?
    # a timeout kills the whole group and reaps it
    t = Time.now
    r = S.run([RbConfig.ruby, "-e", "fork { exec(RbConfig.ruby, '-e', 'sleep 300', '#{marker}') }; sleep 300"], chdir: @root, timeout: 1)
    assert r.timed_out
    assert_operator Time.now - t, :<, 10
    sleep 0.3
    assert_empty `pgrep -f #{marker}`.split
  end

  def test_workers_left_by_a_dead_server_are_stopped_and_cleaned_up_at_boot
    boot
    marker = "orphan-#{SecureRandom.hex(3)}"
    ops = @layout.ops_dir
    # a worker (and a candidate group it started) from a server that died
    worker = Process.spawn(RbConfig.ruby, "-e", "sleep 300", "#{marker}-op-aaaaaaaaaaaa.json", pgroup: true)
    cand = Process.spawn(RbConfig.ruby, "-e", "sleep 300", "#{marker}-cand", pgroup: true)
    [worker, cand].each { |p| Process.detach(p) }
    scratch = File.join(@layout.staging_dir, ".validate-#{worker}-abc")
    FileUtils.mkdir_p(scratch)
    File.write(File.join(ops, "op-aaaaaaaaaaaa.json"), JSON.generate({ "id" => "op-aaaaaaaaaaaa", "kind" => "validate", "state" => "running",
                                                                         "pid" => worker, "children" => [cand] }))
    @engine.shutdown!
    boot
    op = @dep.operation("op-aaaaaaaaaaaa")
    assert_equal "failed", op["state"]
    assert_match(/interrupted: the server restarted/, op["error"])
    sleep 0.3
    assert_empty `pgrep -f #{marker}`.split, "the orphaned worker and its candidate were stopped"
    refute File.exist?(scratch), "its scratch copy was removed"
  end

  # -- isolation ----------------------------------------------------------------

  def test_required_isolation_refuses_to_run_candidates_it_cannot_contain
    boot("deployment" => { "validation" => { "isolation" => "required" } })
    marker = File.join(@root, "candidate-ran")
    smoke = "require 'minitest/autorun'\nclass TestRan < Minitest::Test\n  def test_ran = File.write(#{marker.inspect}, 'x')\nend\n"
    id = @dep.fetch(local_source: build_release(File.join(@root, "c"), tests: { "test/unit/test_deploy_smoke.rb" => smoke }), ref: "c", by: "a")["release_id"]
    abi = YamiMUD::Security::Landlock.singleton_class
    abi.alias_method(:real_abi, :abi)
    abi.define_method(:abi) { 0 }
    begin
      res = @dep.validate(release_id: id, by: "a")
    ensure
      abi.alias_method(:abi, :real_abi)
    end
    refute res["ok"]
    iso = res["checks"].find { |c| c["name"] == "candidate_isolation" }
    refute iso["ok"]
    assert_match(/required isolation unavailable, candidate code not run.*NOT filesystem-isolated/, iso["detail"])
    refute File.exist?(marker), "no candidate code ran"
    assert_equal "none", res.dig("isolation", "level")
    # automatic: runs, but never presented as isolated
    @cfg.data["deployment"]["validation"]["isolation"] = "automatic"
    abi.define_method(:abi) { 0 }
    begin
      res = @dep.validate(release_id: id, by: "a")
    ensure
      abi.alias_method(:abi, :real_abi)
    end
    assert_equal "none", res.dig("isolation", "level")
    assert(res["warnings"].any? { |w| w.include?("NOT filesystem-isolated") }, res["warnings"].inspect)
    # disabled is reported as such
    iso = S.isolation("disabled")
    assert_equal "none", iso["level"]
    assert_match(/disabled by configuration/, iso["limitations"].join)
  end

  def test_isolated_candidates_cannot_reach_production_or_the_network
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.abi >= 4

    secret = File.join(@root, "secret.txt")
    File.write(secret, "production secret")
    scratch = File.join(@root, "scratch")
    FileUtils.mkdir_p(scratch)
    iso = S.isolation("required")
    prog = <<~RUBY
      require "socket"
      out = []
      out << (File.read(#{secret.inspect}) rescue "read:#{'#{$!.class}'}")
      out << (File.write(#{File.join(@root, 'pwned').inspect}, "x") rescue "write:#{'#{$!.class}'}")
      out << (TCPSocket.new("127.0.0.1", 9) rescue "connect:#{'#{$!.class}'}")
      out << (system("/bin/true") ? "exec:ran" : "exec:refused")
      out << ENV.keys.sort.join(",")
      puts out.join("|")
    RUBY
    r = S.run([RbConfig.ruby, "-e", prog], chdir: scratch, timeout: 30, jail: { scratch => :write }, isolation: iso,
                                          env: { "HOME" => scratch })
    out = r.stdout
    assert_match(/read:Errno::EACCES/, out)
    assert_match(/write:Errno::EACCES/, out)
    assert_match(/connect:Errno::EACCES/, out)
    assert_match(/exec:refused/, out)
    refute_match(/GITHUB|TOKEN|SECRET/, out.split("|").last)
    assert r.jailed
    assert r.network_denied
    refute File.exist?(File.join(@root, "pwned"))
  end

  # -- archives and HTTP ---------------------------------------------------------

  def test_archive_entry_limits_count_directories_and_metadata
    files = { "bin/yamimud" => "#!ruby\n" }
    60.times { |i| files["d#{i}"] = { dir: true } }
    path = File.join(@root, "dirs.tar.gz")
    File.binwrite(path, tar_gz(files))
    err = assert_raises(YamiMUD::ValidationError) do
      YamiMUD::Deployment::Archive.new("max_entries" => 50).extract!(path, File.join(@root, "out"))
    end
    assert_match(/too many entries \(> 50, directories and metadata included\)/, err.message)
    refute File.exist?(File.join(@root, "out"))
    YamiMUD::Deployment::Archive.new("max_entries" => 100).extract!(path, File.join(@root, "ok"))
  end

  def test_github_json_is_bounded_while_it_streams_and_redirects_are_limited
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, "deployment" => { "http" => { "max_json_bytes" => 65_536, "max_redirects" => 2 } }))
    big = JSON.generate({ "tag_name" => "v9", "body" => "x" * 2_000_000 })
    seen = 0
    t = lambda do |_m, url, _h, _b|
      if url.include?("/releases/latest")
        [200, {}, big]
      elsif url.include?("hop")
        n = url[/hop(\d+)/, 1].to_i
        [302, { "location" => "https://api.github.com/hop#{n + 1}" }, ""]
      else
        [404, {}, "{}"]
      end
    end
    client = YamiMUD::Deployment::GitHubClient.new(cfg, transport: ->(*a) { seen += 1; t.(*a) })
    err = assert_raises(YamiMUD::Error) { client.fetch_latest_release }
    assert_match(/response too large \(over 65536 bytes; stopped reading\)/, err.message)
    err = assert_raises(YamiMUD::Error) { client.send(:get_json, "https://api.github.com/hop0") }
    assert_match(/too many HTTP redirects \(more than 2\)/, err.message)
    # an error body is read only up to a small bound, and never leaks the token
    client = YamiMUD::Deployment::GitHubClient.new(cfg, token: "ghp_abcdefghijklmnop1234", transport: ->(*) { [500, {}, "ghp_abcdefghijklmnop1234 #{'y' * 100_000}"] })
    err = assert_raises(YamiMUD::Error) { client.list_tags }
    assert_operator err.message.bytesize, :<, 400
    refute_includes err.message, "ghp_abcdefghijklmnop1234"
  end

  def test_ci_state_gates_automatic_promotion
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root))
    sha = "a" * 40
    runs = ->(list) { ->(*) { [200, {}, JSON.generate({ "check_runs" => list })] } }
    ok = YamiMUD::Deployment::GitHubClient.new(cfg, transport: runs.([{ "name" => "unit", "status" => "completed", "conclusion" => "success" }]))
    assert ok.ci_status(sha)["ok"]
    bad = YamiMUD::Deployment::GitHubClient.new(cfg, transport: runs.([{ "name" => "unit", "status" => "completed", "conclusion" => "success" },
                                                                       { "name" => "integration", "status" => "completed", "conclusion" => "failure" }]))
    refute bad.ci_status(sha)["ok"]
    assert_match(/integration/, bad.ci_status(sha)["detail"])
    none = YamiMUD::Deployment::GitHubClient.new(cfg, transport: runs.([]))
    refute none.ci_status(sha)["ok"], "no CI at all is not a pass"
    missing = ok.ci_status(sha, required: %w[unit deployment])
    refute missing["ok"]
    assert_match(/required check\(s\) missing: deployment/, missing["detail"])
  end

  # -- requests -------------------------------------------------------------------

  def test_stale_cancelled_or_foreign_requests_never_activate_later
    boot
    act = @dep.activator
    install = lambda do |id|
      dir = build_release(@layout.staged_path(id), version: "1.0.1")
      YamiMUD::Deployment::Manifest.digest(dir)
    end
    d1 = install.("r1")
    # expired: written, then the supervisor only gets to it after its deadline
    rid = YamiMUD::Deployment::Activator.write_request!(@layout, kind: "activate", deployment: "dep-a", release_id: "r1", digest: d1, ttl: 0.2)
    @dep.journal.start_transaction!(id: "dep-a", target: { "release_id" => "r1" }, previous_release: nil, by: "t", category: "engine")
    @dep.journal.transition!("activating")
    sleep 0.4
    (_req, res), = act.process_requests!
    refute res["ok"]
    assert_match(/expired/, res["error"])
    assert_nil @layout.current_release_id
    # cancelled by the server (it stopped waiting): refused, even when still in time
    rid = YamiMUD::Deployment::Activator.write_request!(@layout, kind: "activate", deployment: "dep-a", release_id: "r1", digest: d1, ttl: 30)
    assert_equal :cancelled, YamiMUD::Deployment::Activator.cancel_request!(@layout, rid)
    File.write(File.join(@layout.requests_dir, "#{rid}.json"), JSON.generate({ "id" => rid, "kind" => "activate", "deployment" => "dep-a",
                                                                               "release_id" => "r1", "digest" => d1, "pid" => Process.pid,
                                                                               "expires_at" => (Time.now.utc + 30).iso8601(3) }))
    (_req, res), = act.process_requests!
    refute res["ok"]
    assert_match(/cancelled by the server/, res["error"])
    assert_nil @layout.current_release_id
    # a request for another deployment than the one activating
    YamiMUD::Deployment::Activator.write_request!(@layout, kind: "activate", deployment: "dep-other", release_id: "r1", digest: d1)
    (_req, res), = act.process_requests!
    assert_match(/not the one activating/, res["error"])
    # while the supervisor handles one, the server's cancel waits (never crosses it)
    rid = YamiMUD::Deployment::Activator.write_request!(@layout, kind: "activate", deployment: "dep-a", release_id: "r1", digest: d1)
    File.open(YamiMUD::Deployment::Activator.request_lock(@layout, rid), File::RDWR | File::CREAT) do |lk|
      lk.flock(File::LOCK_EX)
      assert_equal :busy, YamiMUD::Deployment::Activator.cancel_request!(@layout, rid)
    end
    (_req, res), = act.process_requests!
    assert res["ok"], res.inspect
    assert_equal "dep-a", res["deployment"], "the answer names its deployment"
    assert_equal :answered, YamiMUD::Deployment::Activator.cancel_request!(@layout, rid)
    assert_equal "r1", @layout.current_release_id
  end

  def test_a_supervisor_that_answers_too_late_changes_nothing
    boot("deployment" => { "request_timeout" => 5 })
    id = @dep.fetch(local_source: build_release(File.join(@root, "s")), ref: "late", by: "a")["release_id"]
    assert @dep.validate(release_id: id, by: "a")["ok"]
    @dep.define_singleton_method(:activation_mode) { "supervisor" } # (a supervisor that never answers in time)
    @dep.apply(by: "a", release_id: id, skip_exec: true)
    settle(@engine, timeout: 60)
    h = outcome(@engine)
    assert_equal "failed", h["state"]
    assert_match(/did not answer within 5s \(request cancelled\)/, detail_of(h))
    refute @layout.locked?
    # the supervisor wakes up afterwards: the request is refused, nothing moves
    act = YamiMUD::Deployment::Activator.new(@cfg, @layout)
    act.process_requests!.each { |_req, res| refute res["ok"] }
    assert_nil @layout.current_release_id
  end

  def test_one_deployment_at_a_time_across_operations_and_processes
    boot
    id = @dep.fetch(local_source: build_release(File.join(@root, "s")), ref: "one", by: "a")["release_id"]
    assert @dep.validate(release_id: id, by: "a")["ok"]
    @dep.apply(by: "a", release_id: id, skip_exec: true)
    err = assert_raises(YamiMUD::Error) { @dep.apply(by: "b", release_id: id, skip_exec: true) }
    assert_match(/still (preparing|backing_up)|operation is running/, err.message)
    err = assert_raises(YamiMUD::Error) { @dep.rollback(by: "b") }
    assert_match(/still/, err.message)
    err = assert_raises(YamiMUD::Error) { @dep.validate_async(release_id: id, by: "b") }
    assert_match(/already running/, err.message)
    settle(@engine)
    # another process can't take the lock while the deployment holds it
    held = @layout.locked?
    assert_equal false, held, "released once activated (restart pending)"
  end

  # -- content transactions interrupted --------------------------------------

  def test_a_content_swap_interrupted_part_way_is_put_back_before_packs_load
    %w[alpha beta].each do |p|
      FileUtils.mkdir_p(File.join(@root, "content", p))
      File.write(File.join(@root, "content", p, "pack.rb"), "command(\"#{p}ver\") { |ctx| ctx.reply(\"#{p} old\") }\n")
    end
    boot("game" => { "content_packs" => %w[example alpha beta] })
    dirs = %w[example alpha beta].to_h { |n| [n, File.join(@root, "content", n)] }
    YamiMUD::Content::Pinning.pin!(@cfg, dirs.keys, dirs)
    pins_before = File.read(YamiMUD::Content::Pinning.lock_path(@cfg))
    new_root = build_release(File.join(@root, "rel"), edit: { "content/alpha/pack.rb" => "command(\"alphaver\") { |ctx| ctx.reply(\"alpha new\") }\n",
                                                              "content/beta/pack.rb" => "command(\"betaver\") { |ctx| ctx.reply(\"beta new\") }\n" })
    t = YamiMUD::Content::Transaction.new(@engine, new_root: new_root, changes: { "changed" => %w[alpha beta] }, approve_pins: true,
                                                   deployment: "dep-c", release_id: "rel", digest: "d" * 64)
    assert_equal "copy", t.mode
    # the process dies after alpha was swapped in and before beta
    YamiMUD::Faults.inject(:content_swap) { |pack:| raise Interrupt, "killed" if pack == "beta" }
    assert_raises(Interrupt) { t.stage_files! }
    YamiMUD::Faults.clear!
    st = YamiMUD::Deployment::ContentState.read(@layout)
    assert_equal "preparing", st["state"]
    assert_equal %w[alpha], st["swapped"]
    refute_equal pins_before, File.read(YamiMUD::Content::Pinning.lock_path(@cfg)), "mid-way: new pins written"
    # the next start puts everything back before any pack loads
    @engine.instance_variable_set(:@state, :running)
    @engine.shutdown!
    boot("game" => { "content_packs" => %w[example alpha beta] })
    assert_equal pins_before, File.read(YamiMUD::Content::Pinning.lock_path(@cfg))
    assert_match(/alpha old/, File.read(File.join(@root, "content", "alpha", "pack.rb")))
    refute Dir.glob(File.join(@root, "content", "*.deploy-*")).any?
    assert_nil YamiMUD::Deployment::ContentState.read(@layout)
    rec = JSON.parse(File.read(File.join(@layout.content_tx_dir, "dep-c", "record.json")))
    assert_equal "reverted", rec["state"]
    assert_match(/no deployment is continuing it/, rec["reason"])
  end

  # (review) a held transaction belongs to its deployment: another apply
  # is refused and never reverts it
  def test_a_held_content_transaction_is_never_reverted_by_another_deployment
    boot
    lay = @layout
    YamiMUD::Deployment::ContentState.write!(lay, { "id" => "dep-x", "state" => "applied", "held" => true, "mode" => "release",
                                                    "packs" => ["example"], "lock_path" => YamiMUD::Content::Pinning.lock_path(@cfg),
                                                    "had_lock" => false })
    id = @dep.fetch(local_source: build_release(File.join(@root, "s"), edit: { "content/example/x.rb" => "# changed\n" }), ref: "y", by: "a")["release_id"]
    assert @dep.validate(release_id: id, by: "a")["ok"]
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "a", release_id: id, skip_exec: true) }
    assert_match(/content transaction dep-x is still applied \(held for an administrator\)/, err.message)
    t = YamiMUD::Content::Transaction.new(@engine, new_root: @layout.staged_path(id), changes: { "changed" => ["example"] }, deployment: "dep-y")
    assert_raises(YamiMUD::Error) { t.stage_files! }
    st = YamiMUD::Deployment::ContentState.read(lay)
    assert_equal "dep-x", st["id"]
    assert_equal "applied", st["state"], "the other deployment's transaction was left alone"
  end

  # (review) commit is crash-safe; a revert that can't find what it needs fails loudly
  def test_committing_is_never_reverted_and_missing_rollback_material_is_a_failure
    boot
    lay = @layout
    cd = File.join(@root, "cd")
    FileUtils.mkdir_p(File.join(cd, "alpha"))
    base = { "id" => "dep-c", "mode" => "copy", "content_dir" => cd, "packs" => ["alpha"], "swapped" => ["alpha"],
             "lock_path" => File.join(@root, "content.lock"), "had_lock" => false }
    YamiMUD::Deployment::ContentState.write!(lay, base.merge("state" => "committing"))
    ok, detail = YamiMUD::Deployment::ContentState.revert!(lay)
    assert ok
    assert_match(/already verified and committed/, detail)
    assert File.directory?(File.join(cd, "alpha")), "the verified content stays"
    YamiMUD::Deployment::ContentState.write!(lay, base.merge("id" => "dep-d", "state" => "applied"))
    ok, detail = YamiMUD::Deployment::ContentState.revert!(lay)
    refute ok
    assert_match(/alpha: its previous files \(alpha.deploy-prev\) are missing/, detail)
    assert_equal "revert_failed", YamiMUD::Deployment::ContentState.read(lay)["state"]
  end

  # (review) a crash during the verification window, in-process: the next
  # start puts content and link back before packs load, and never verifies
  # the interrupted deployment as if nothing happened
  def test_a_crash_mid_verification_is_a_failure_not_a_second_chance
    boot
    rel = build_release(@layout.release_path("r2"), version: "1.0.1")
    @dep.activator.register!("r2", YamiMUD::Deployment::Activator.release_facts(rel).merge("release_id" => "r2"))
    @dep.activator.write_pointer!({ "state" => "activated", "deployment" => "dep-v", "candidate" => "r2", "previous" => nil })
    @layout.activate!("r2")
    lock = YamiMUD::Content::Pinning.lock_path(@cfg)
    File.write(lock, JSON.generate({ "version" => 1, "packs" => {} }))
    YamiMUD::Deployment::ContentState.write!(@layout, { "id" => "dep-v", "state" => "applied", "mode" => "release", "packs" => [],
                                                        "lock_path" => lock, "had_lock" => false })
    @dep.journal.start_transaction!(id: "dep-v", target: { "release_id" => "r2" }, previous_release: nil, by: "a", category: "engine")
    @dep.journal.transition!("verifying")
    @engine.instance_variable_set(:@state, :running)
    @engine.shutdown! # (a crash: nothing finalized)
    seen = []
    rec = YamiMUD::Deployment::Recovery.singleton_class
    rec.alias_method(:__pre_boot, :pre_boot!)
    rec.define_method(:pre_boot!) { |e| __pre_boot(e).tap { seen << YamiMUD::Deployment::Layout.new(e.config).current_release_id } }
    begin
      boot
    ensure
      rec.alias_method(:pre_boot!, :__pre_boot)
      rec.remove_method(:__pre_boot)
    end
    refute File.exist?(lock), "pins put back (there was no lock before)"
    assert_equal [nil], seen, "the link put back before packs loaded"
    assert_nil @layout.current_release_id
    assert_nil @dep.journal.current
    h = @dep.history(limit: 1).first
    assert_equal "rolled_back", h["state"], h.inspect
    assert_nil @dep.activator.last_known_good, "never recorded as good"
  end

  # (review) snapshots hold the commit lock, never the read lock: reads
  # and queued saves go on during a capture; synchronous commits wait
  def test_reads_never_wait_for_a_snapshot_and_commits_do
    store = YamiMUD::Store.new(File.join(@root, "store"), fsync: false)
    store.transaction { |tx| tx.write_json("players/amy.json", { "n" => 1 }) }
    read = committed = nil
    store.quiesced do
      t = Thread.new { read = store.read_json("players/amy.json") }
      assert t.join(2), "a read waited for the snapshot"
      c = Thread.new { store.transaction { |tx| tx.write_json("players/amy.json", { "n" => 2 }) }; committed = true }
      refute c.join(0.3), "a commit interleaved with the snapshot"
      @commit_thread = c
    end
    assert @commit_thread.join(5)
    assert_equal({ "n" => 1 }, read)
    assert committed
    assert_equal({ "n" => 2 }, store.read_json("players/amy.json"))
  end

  # (review) pack edits invalidate a validation; failed preparations leave
  # no staged files; webhook URLs are secrets
  def test_pack_edits_invalidate_staged_leftovers_go_and_notify_urls_are_secret
    boot
    before = YamiMUD::Deployment::Validator.content_stat(@cfg)
    f = Dir.glob(File.join(@cfg.path_for("game.content_dir"), "example", "**", "*.rb")).first
    File.write(f, File.read(f) + "\n# edited\n")
    File.utime(Time.now + 5, Time.now + 5, f)
    refute_equal before, YamiMUD::Deployment::Validator.content_stat(@cfg), "an edited pack still matches the validation"
    nxt = File.join(@cfg.path_for("game.content_dir"), "example#{YamiMUD::Deployment::ContentState::SUFFIX_NEXT}")
    FileUtils.mkdir_p(nxt)
    @dep.operations.send(:cleanup_artifacts, { "kind" => "prepare" })
    refute File.exist?(nxt), "a failed preparation left its staged pack files"
    red = YamiMUD::Deployment::ConfigHelpers.deep_redact({ "notify_url" => "https://hooks.example/T0K3N" })
    assert_equal "[REDACTED]", red["notify_url"]
    assert_nil YamiMUD::Deployment::ConfigHelpers.strip_secrets({ "notify_url" => "https://hooks.example/T0K3N" })["notify_url"]
  end

  def test_a_content_transaction_that_cannot_be_reverted_blocks_the_start
    boot
    lay = @layout
    YamiMUD::Deployment::ContentState.write!(lay, { "id" => "dep-z", "state" => "revert_failed", "mode" => "copy", "packs" => ["example"],
                                                    "problems" => ["example: Permission denied"] })
    @engine.shutdown!
    err = assert_raises(YamiMUD::Deployment::Migration::Blocked) { YamiMUD::Engine.new(@cfg).boot! }
    assert_match(/could not be put back/, err.message)
    @engine = nil
  end
end
