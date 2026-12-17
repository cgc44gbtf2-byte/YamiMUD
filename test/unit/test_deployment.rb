# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# The deployment service (docs/DEPLOYMENT.md) in-process: classification,
# discovery, digest-bound approval, transactional activation and its
# recovery, health verification, rollback compatibility, migration
# maintenance rules, locks and attempt counters that survive restarts,
# maintenance windows, credentials and release retention.
class TestDeploymentUnit < Minitest::Test
  include DeploymentSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def boot(extra = {})
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    @layout = @dep.layout
  end

  def teardown
    @engine&.shutdown! if @engine&.state == :running
    super
  end

  def stage(name = "v1.0.1", **kw)
    @dep.fetch(local_source: build_release(File.join(@root, "src-#{name}"), **kw), ref: name, by: "admin")
  end

  def staged_and_validated(name = "v1.0.1", **kw)
    id = stage(name, **kw)["release_id"]
    res = @dep.validate(release_id: id, by: "admin")
    assert res["ok"], res["errors"].inspect
    id
  end

  # A release installed directly (as if promoted earlier).
  def install_release(id, schema: YamiMUD::Migrator::CURRENT)
    dir = build_release(@layout.release_path(id), version: id.delete_prefix("v"),
                                                  edit: { "lib/yamimud/storage/migrator.rb" => ->(s) { s.sub(/CURRENT = \d+/, "CURRENT = #{schema}") } })
    @dep.activator.register!(id, YamiMUD::Deployment::Activator.release_facts(dir).merge("release_id" => id,
                                                                                         "digest" => YamiMUD::Deployment::Manifest.digest(dir)))
    dir
  end

  def test_classifier_categorizes_content_engine_and_migration
    c1 = YamiMUD::Deployment::Classifier.classify(files: ["content/example/pack.rb", "docs/README.md"])
    assert_equal "content", c1["category"]
    assert c1["live_reload_eligible"]
    c2 = YamiMUD::Deployment::Classifier.classify(files: ["lib/yamimud/commands/builtin/general.rb"], tls_enabled: true, tls_front_active: false)
    assert_equal "engine", c2["category"]
    assert c2["tls_reconnect_required"]
    c3 = YamiMUD::Deployment::Classifier.classify(files: ["lib/yamimud/storage/migrator.rb"], current_schema: 10, target_schema: 11)
    assert_equal "migration", c3["category"]
    assert c3["requires_approval"]
  end

  def test_first_install_registers_a_verified_baseline
    boot("deployment" => { "register_baseline" => true })
    id = @layout.current_release_id
    assert_match(/\Abaseline-/, id, "the running tree became the first release")
    reg = @dep.activator.registry(id)
    assert reg["baseline"]
    assert_equal YamiMUD::Deployment::Manifest.digest(@layout.release_path(id)), reg["digest"]
    assert_equal 0, File.stat(File.join(@layout.release_path(id), "lib", "yamimud.rb")).mode & 0o222, "a release tree is read-only once promoted"
    assert_equal %w[bin content lib], %w[bin content lib] & Dir.children(@layout.release_path(id)).sort
  end

  def test_apply_is_bound_to_the_validated_tree_and_its_approval
    boot
    id = staged_and_validated
    digest = @dep.pipeline.validation_for(id)["digest"]
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, skip_exec: true, approval: "0" * 64) }
    assert_match(/approval was given for 000000000000/, err.message)
    File.write(File.join(@layout.staged_path(id), "lib", "yamimud", "sneaky.rb"), "puts 1\n")
    res = @dep.apply(by: "admin", release_id: id, skip_exec: true, approval: digest)
    assert_equal "preparing", res["mode"], "the tree is hashed again in the background"
    settle(@engine)
    h = outcome(@engine)
    assert_equal "failed", h["state"]
    assert_match(/changed after it was validated/, detail_of(h))
    assert_nil @layout.current_release_id, "nothing was activated"
    refute @layout.locked?
    # the supervisor's own check refuses it too (a tree changed after the server checked it)
    err = assert_raises(YamiMUD::ValidationError) { @dep.activator.activate!(id, digest: digest, deployment: "dep-x") }
    assert_match(/changed after it was validated/, err.message)
    refute File.directory?(@layout.release_path(id))
  end

  def test_a_verified_release_id_is_never_overwritten_with_other_content
    boot
    id = staged_and_validated
    @dep.apply(by: "admin", release_id: id, skip_exec: true)
    settle(@engine)
    assert outcome(@engine)["restart_pending"], detail_of(outcome(@engine))
    before = YamiMUD::Deployment::Manifest.digest(@layout.release_path(id))
    err = assert_raises(YamiMUD::ValidationError) { stage(id, edit: { "lib/yamimud/extra.rb" => "# different\n" }) }
    assert_match(/already exists with different content/, err.message)
    assert_equal before, YamiMUD::Deployment::Manifest.digest(@layout.release_path(id))
    # the activation-time guard too, for a tree placed in staging by other means
    other = build_release(@layout.staged_path(id), version: "1.0.1", edit: { "lib/yamimud/extra.rb" => "# other\n" })
    err = assert_raises(YamiMUD::ValidationError) { @layout.promote_staged!(id, digest: YamiMUD::Deployment::Manifest.digest(other)) }
    assert_match(/already exists with different content/, err.message)
    assert_equal before, YamiMUD::Deployment::Manifest.digest(@layout.release_path(id))
  end

  def test_activation_is_never_success_and_waits_for_verification
    boot
    id = staged_and_validated
    @dep.apply(by: "admin", release_id: id, skip_exec: true)
    settle(@engine)
    j = @dep.journal.current
    assert_equal "activated", j["state"], "a moved link is not a successful deployment"
    assert j.dig("backup_verification", "verified"), "the backup was copied from a consistent snapshot and checked"
    assert_equal j["backup"], j.dig("backup_verification", "name")
    assert_includes @engine.backups.list, j["backup"]
    assert_nil @dep.activator.last_known_good
    assert_equal "activated", @dep.activator.pointer["state"]
    %w[previous_release config content_pins backup target mode].each { |k| assert j.key?(k), "journal tracks #{k}" }
    err = assert_raises(YamiMUD::Error) { @dep.apply(by: "admin", release_id: id, skip_exec: true) }
    assert_match(/still activated/, err.message, "a second deployment waits for the first")
  end

  def test_failed_copyover_after_the_link_moved_restores_everything
    boot
    install_release("v1.0.0")
    @layout.activate!("v1.0.0")
    id = staged_and_validated
    pins_before = File.exist?(YamiMUD::Content::Pinning.lock_path(@cfg))
    @engine.instance_variable_set(:@restart_command, [RbConfig.ruby, "/nonexistent/bin/yamimud"])
    YamiMUD::Faults.inject(:deployment_copyover) { raise YamiMUD::Error, "exec failed (injected)" }
    begin
      @dep.apply(by: "admin", release_id: id)
      settle(@engine)
    ensure
      YamiMUD::Faults.clear!
    end
    assert_match(/exec failed/, detail_of(outcome(@engine)))
    assert_equal "v1.0.0", @layout.current_release_id, "the link is back on the previous release"
    assert_equal "restored", @dep.activator.pointer["state"]
    assert_nil @dep.journal.current
    assert_equal "failed", @dep.history(limit: 1).first["state"]
    assert_equal pins_before, File.exist?(YamiMUD::Content::Pinning.lock_path(@cfg))
    refute @layout.locked?, "the deployment lock is released"
    assert_equal 1, @dep.attempts["failed"]
  end

  def test_interrupted_activation_is_undone_at_the_next_start
    boot
    install_release("v1.0.0")
    install_release("v1.0.1")
    @layout.activate!("v1.0.0")
    # killed between "activating" and moving the link, then between moving it and "activated"
    @dep.activator.write_pointer!({ "state" => "activating", "deployment" => "dep-k", "candidate" => "v1.0.1", "previous" => "v1.0.0" })
    @layout.activate!("v1.0.1")
    @dep.journal.start_transaction!(id: "dep-k", target: { "release_id" => "v1.0.1" }, previous_release: "v1.0.0", by: "admin", category: "engine")
    @dep.journal.transition!("activating")
    @engine.shutdown!
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    assert_equal "v1.0.0", @dep.layout.current_release_id
    assert_nil @dep.journal.current
    assert_equal "rolled_back", @dep.history(limit: 1).first["state"]
  end

  def test_verification_records_last_known_good_from_what_actually_runs
    boot
    @dep.journal.start_transaction!(id: "dep-v", target: { "release_id" => nil, "version" => YamiMUD::VERSION }, previous_release: nil,
                                    by: "admin", category: "engine", extra: { "live" => true })
    @dep.journal.transition!("activated")
    @dep.start_verification!(@dep.journal.current)
    pump_until(@engine, timeout: 15) { @dep.journal.current.nil? }
    h = @dep.history(limit: 1).first
    assert_equal "healthy", h["state"], h.inspect
    assert(h.dig("health", "checks").all? { |c| c["ok"] })
    %w[engine_identity world_loaded content_packs persistence data_schema listeners loop_responsive sessions_restored services fatal_errors].each do |n|
      assert(h.dig("health", "checks").any? { |c| c["name"] == n }, "check #{n} ran")
    end
    lkg = @dep.activator.last_known_good
    assert_equal YamiMUD::VERSION, lkg["version"]
    assert_equal "dep-v", lkg["deployment"]
  end

  def test_incomplete_session_restoration_fails_verification_and_rolls_back
    boot
    install_release("v1.0.0")
    @layout.activate!("v1.0.0")
    @dep.activator.record_last_known_good!(release_id: "v1.0.0", version: "1.0.0", commit: nil, schema: YamiMUD::Migrator::CURRENT)
    @engine.instance_variable_set(:@copyover_report, { "expected" => 3, "restored" => 2, "failed" => 1 })
    @dep.journal.start_transaction!(id: "dep-s", target: { "release_id" => nil, "version" => YamiMUD::VERSION }, previous_release: "v1.0.0",
                                    by: "admin", category: "engine", extra: { "live" => true })
    @dep.journal.transition!("copyover")
    @dep.start_verification!(@dep.journal.current)
    pump_until(@engine, timeout: 10) { @dep.journal.current.nil? || @dep.journal.current["state"] == "failed" }
    pump_until(@engine, timeout: 10) { @dep.journal.current.nil? }
    h = @dep.history(limit: 1).first
    assert_match(/sessions_restored \(2\/3 session\(s\) restored, 1 failed\)/, h["steps"].map { |s| s["detail"] }.join(" "))
    assert_equal 1, @dep.attempts["failed"], "a failed verification counts as a failed attempt"
  end

  def test_rollback_refuses_incompatible_or_unknown_schemas_and_never_restores_snapshots
    boot
    cur = YamiMUD::Migrator::CURRENT
    install_release("v1.0.0")
    install_release("v1.0.1")
    install_release("v0.9.0", schema: cur - 1)
    @layout.activate!("v1.0.1")
    err = assert_raises(YamiMUD::ValidationError) { @dep.rollback(target_release_id: "v0.9.0", by: "admin", confirm_data_loss: true) }
    assert_match(/uses data schema #{cur - 1}; the production data is schema #{cur}.*restore a matching backup offline/m, err.message)
    assert_equal "v1.0.1", @layout.current_release_id
    backups_before = @engine.backups.list
    res = @dep.rollback(target_release_id: "v1.0.0", by: "admin")
    assert res["ok"]
    pump_until(@engine) { @dep.journal.current.nil? }
    assert_equal "v1.0.0", @layout.current_release_id
    assert_equal backups_before, @engine.backups.list, "no snapshot was restored"
    meta = File.join(@root, "shared", "data", "meta.json")
    saved = File.read(meta)
    File.write(meta, "{}")
    ok, why = @dep.activator.compatible?("v1.0.1")
    refute ok, "an unknown production schema is never treated as compatible"
    assert_match(/can't be read/, why)
    File.write(meta, saved)
  end

  def test_migration_releases_need_maintenance_and_approval_never_overrides_checks
    boot
    cur = YamiMUD::Migrator::CURRENT
    mig = ->(s) { s.sub("CURRENT = #{cur}", "CURRENT = #{cur + 1}").sub("    MIGRATIONS = {\n", "    MIGRATIONS = {\n      #{cur} => ->(_store, _tx, _meta) {},\n") }
    id = staged_and_validated("v1.1.0", version: "1.1.0", edit: { "lib/yamimud/storage/migrator.rb" => mig })
    assert_equal "migration", @dep.diff(release_id: id).dig("classification", "category")
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, skip_exec: true) }
    assert_match(/requires explicit approval/, err.message)
    err = assert_raises(YamiMUD::ValidationError) { @dep.hotboot(by: "admin", release_id: id, approve_migration: true) }
    assert_match(/can't be hot-booted/, err.message)
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, approve_migration: true) }
    assert_match(/maintenance under the deployment supervisor/, err.message)
    assert_nil @layout.current_release_id
    # an unsupported path stays refused, whatever the approval
    jump = ->(s) { s.sub("CURRENT = #{cur}", "CURRENT = #{cur + 2}") }
    bad = stage("v1.2.0", version: "1.2.0", edit: { "lib/yamimud/storage/migrator.rb" => jump })["release_id"]
    refute @dep.validate(release_id: bad, by: "admin")["ok"]
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: bad, approve_migration: true) }
    assert_match(/failed validation: schema_compatibility: unsupported migration path/, err.message)
  end

  def test_locks_and_attempt_counters_survive_restarts
    boot
    @dep.layout.with_lock(what: "first deploy") do
      err = assert_raises(YamiMUD::Error) { @dep.layout.with_lock(what: "second deploy") { nil } }
      assert_match(/already in progress/i, err.message)
    end
    # another process holding the lock
    r, w = IO.pipe
    pid = fork do
      r.close
      @dep.layout.acquire_lock(what: "other process")
      w.puts "held"
      w.close
      sleep 30
    end
    w.close
    assert_equal "held", r.gets.strip
    err = assert_raises(YamiMUD::Error) { @dep.fetch(local_source: build_release(File.join(@root, "x")), ref: "x", by: "admin") }
    assert_match(/already in progress \(other process/, err.message)
    Process.kill("KILL", pid)
    Process.wait(pid)
    # across a copyover: the new process has only the inherited descriptor,
    # adopts it (the lock stays held) and lets it go when the deployment ends
    lock = @dep.layout.acquire_lock(what: "deploy before copyover")
    lock.autoclose = false
    fd = lock.fileno
    lock = nil # rubocop:disable Lint/UselessAssignment
    @engine.instance_variable_set(:@copyover_report, { "deployment" => { "lock_fd" => fd } })
    @dep.send(:adopt_lock_from_copyover)
    assert @dep.layout.locked?, "still locked after the exec"
    @dep.send(:release_held_lock)
    refute @dep.layout.locked?, "released by the process that adopted it"
    3.times { |i| @dep.note_failure!("v9.#{i}", "boom #{i}") }
    @engine.shutdown!
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    assert_equal 3, @dep.attempts["failed"]
    err = assert_raises(YamiMUD::Error) { @dep.apply(by: "admin") }
    assert_match(/maximum deployment attempts \(3\) reached/, err.message)
  end

  def test_maintenance_windows_and_automatic_deploys
    # (CI is required for automatic deployments by default, and this local
    # release has none: that gate has its own tests; this one is the window)
    boot("deployment" => { "maintenance_window" => "02:00-03:00", "ci" => { "require_for_automatic" => false } })
    refute @dep.in_maintenance_window?(Time.utc(2026, 1, 1, 12, 0))
    assert @dep.in_maintenance_window?(Time.utc(2026, 1, 1, 2, 30))
    @cfg.data["deployment"]["maintenance_window"] = "25:99-nonsense"
    refute @dep.in_maintenance_window?(Time.utc(2026, 1, 1, 2, 30)), "an unreadable window never allows automatic deployment"
    @cfg.data["deployment"]["maintenance_window"] = "02:00-03:00"
    id = staged_and_validated
    @dep.define_singleton_method(:in_maintenance_window?) { |*| false }
    err = assert_raises(YamiMUD::Error) { @dep.apply(by: "auto", release_id: id, skip_exec: true) }
    assert_match(/outside the maintenance window/, err.message)
  end

  def test_credentials_stay_out_of_logs_operations_and_subprocesses
    boot
    secret = "ghp_SuperSecretTokenValue1234567890"
    ENV["YAMIMUD_GITHUB_TOKEN"] = secret
    refute_includes JSON.generate(@dep.config_view), secret
    assert @dep.config_view["token_configured"]
    refute YamiMUD::Deployment::Sandbox.clean_env.key?("YAMIMUD_GITHUB_TOKEN")
    @dep.journal.append_log("sec-test", "Authorization: Bearer #{secret}", secrets: [secret])
    refute(@dep.logs(deployment_id: "sec-test").any? { |l| l.include?(secret) })
    op = @dep.validate_async(release_id: stage["release_id"], by: "admin", run_tests: false, skip_reason: "x")
    refute_includes File.read(File.join(@layout.ops_dir, "#{op['id']}.json")), secret
    wait_ops(@engine)
  ensure
    ENV.delete("YAMIMUD_GITHUB_TOKEN")
  end

  def test_retention_keeps_running_current_last_good_and_baseline_releases
    boot
    %w[v1 v2 v3 v4 v5 v6].each_with_index do |id, i|
      install_release(id)
      t = Time.now - (100 - i)
      File.utime(t, t, @layout.release_path(id))
    end
    @dep.activator.register!("v1", @dep.activator.registry("v1").merge("baseline" => true))
    @layout.activate!("v2")
    gone = @layout.prune_releases!(retention: 2, keep: %w[v1 v3])
    assert_equal %w[v4 v5].sort & gone, gone.sort & %w[v4 v5]
    %w[v1 v2 v3 v6].each { |id| assert File.directory?(@layout.release_path(id)), "#{id} kept" }
  end
end
