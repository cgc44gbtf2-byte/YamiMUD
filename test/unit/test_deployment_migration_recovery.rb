# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"
require "open3"
require "timeout"

# The durable migration state machine (Deployment::Migration,
# docs/DEPLOYMENT.md#migrations): the supervisor's side run for real (its
# backup, the candidate's own bin/yamimud --migrate and --fsck as
# subprocesses), interrupted after every durable state and resumed by a
# new supervisor; refusals without a verified backup; part-way failures
# stopping for an administrator; and starts that must not happen while a
# migration is unfinished.
class TestDeploymentMigrationRecovery < Minitest::Test
  include DeploymentSupport

  class SimulatedCrash < Exception; end # rubocop:disable Lint/InheritException

  CUR = YamiMUD::Migrator::CURRENT

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    cfg = deployment_config(@root)
    FileUtils.mkdir_p(File.join(@root, "shared", "config"))
    @cfg_path = File.join(@root, "shared", "config", "yamimud.yml")
    File.write(@cfg_path, YAML.dump(cfg))
    @config = YamiMUD::Config.load(@cfg_path, root: @root)
    @layout = YamiMUD::Deployment::Layout.new(@config)
    @layout.ensure_directories!
    store = YamiMUD::Store.new(@config.path_for("storage.data_dir"), fsync: false)
    YamiMUD::Migrator.new(store).migrate!
    store.write_json("progress.json", { "name" => "Aria", "gold" => 42 }) # (saved progress, before the stop)
  end

  def teardown
    YamiMUD::Faults.clear!
    super
  end

  def supervisor = YamiMUD::Deployment::Supervisor.new(@config, argv: ["--config", @cfg_path, "--root", @root], launcher_root: @root, out: nil)
  def data_schema = JSON.parse(File.read(File.join(@config.path_for("storage.data_dir"), "meta.json")))["schema"]
  def current = YamiMUD::Deployment::Migration.current(@layout)

  def migrator_edit(steps)
    lambda do |s|
      extra = steps.map { |from, body| "      #{from} => ->(_store, _tx, _meta) { #{body} },\n" }.join
      s.sub("CURRENT = #{CUR}", "CURRENT = #{CUR + steps.size}").sub("    MIGRATIONS = {\n", "    MIGRATIONS = {\n#{extra}")
    end
  end

  # v1 runs (current); v2 (schema CUR+n) is staged; the old server has
  # handed the migration over (engine record "quiescing").
  def handed_over(steps: { CUR => "" })
    v1 = build_release(@layout.release_path("v1"), version: "1.0.0")
    YamiMUD::Deployment::Manifest.freeze_tree!(v1)
    sup = supervisor
    sup.activator.register!("v1", YamiMUD::Deployment::Activator.release_facts(v1).merge("release_id" => "v1",
                                                                                          "digest" => YamiMUD::Deployment::Manifest.digest(v1)))
    @layout.activate!("v1")
    v2 = build_release(@layout.staged_path("v2"), version: "1.1.0", edit: { "lib/yamimud/storage/migrator.rb" => migrator_edit(steps) })
    digest = YamiMUD::Deployment::Manifest.digest(v2)
    doc = YamiMUD::Deployment::Migration.start!(@layout, id: "dep-m1", release_id: "v2", digest: digest, from_schema: CUR,
                                                         to_schema: CUR + steps.size, by: "admin", previous_release: "v1")
    doc = YamiMUD::Deployment::Migration.transition!(@layout.engine_migration_path, doc, "preparing")
    YamiMUD::Deployment::Migration.transition!(@layout.engine_migration_path, doc, "quiescing")
  end

  def test_a_handed_over_migration_runs_every_state_with_real_subprocesses
    handed_over
    assert_equal :resumed, supervisor.resume_migration, "nothing to stop for: start the migrated release"
    m = current
    assert_equal "verifying", m["state"]
    assert_equal %w[pending preparing quiescing backing_up activating migrating validating starting verifying], m["history"].map { |h| h["state"] }
    assert_equal CUR + 1, data_schema
    assert_equal "v2", @layout.current_release_id
    assert m.dig("backup", "verified")
    bdir = File.join(@config.path_for("storage.backup_dir"), m.dig("backup", "name"))
    assert_equal CUR, JSON.parse(File.read(File.join(bdir, "meta.json")))["schema"], "the backup holds the data as it was before"
    assert_equal 42, JSON.parse(File.read(File.join(bdir, "progress.json")))["gold"], "and everything saved before the stop"
    # the migrated release may start; the previous one may not
    assert YamiMUD::Deployment::Migration.gate!(@layout, running_release: "v2")
    err = assert_raises(YamiMUD::Deployment::Migration::Blocked) { YamiMUD::Deployment::Migration.gate!(@layout, running_release: "v1") }
    assert_match(/data was migrated for v2/, err.message)
  end

  # Killed right after each durable state was written: a new supervisor
  # resumes from it, and the end result is the same (one migration, one
  # schema step, a verified backup).
  %w[backing_up activating migrating validating starting].each do |state|
    define_method(:"test_interrupted_at_#{state}_is_resumed_safely") do
      handed_over
      crash_at = state
      YamiMUD::Faults.inject(:migration_state) do |state:, **|
        if state == crash_at
          YamiMUD::Faults.clear!(:migration_state)
          raise SimulatedCrash, "supervisor killed after writing #{state}"
        end
      end
      assert_raises(SimulatedCrash) { supervisor.resume_migration }
      assert_equal state, current["state"], "the state was durable before the step"
      # a regular start is refused meanwhile (except the migrated release once it is starting)
      unless state == "starting"
        assert_raises(YamiMUD::Deployment::Migration::Blocked) { YamiMUD::Deployment::Migration.gate!(@layout, running_release: "v1") }
      end
      assert_equal :resumed, supervisor.resume_migration
      m = current
      assert_equal "verifying", m["state"], m["history"].inspect
      assert_equal CUR + 1, data_schema
      assert_equal "v2", @layout.current_release_id
      assert m.dig("backup", "verified")
      assert_includes Dir.children(@config.path_for("storage.backup_dir")), m.dig("backup", "name")
    end
  end

  def test_no_verified_backup_no_migration
    handed_over
    doc = YamiMUD::Deployment::Migration.read(@layout.engine_migration_path)
    YamiMUD::Deployment::Migration.transition!(@layout.supervisor_migration_path, doc, "activating", "(a record without a backup)")
    assert_nil supervisor.resume_migration
    m = current
    assert_equal "failed", m["state"]
    assert_match(/no verified pre-migration backup/, m["history"].last["detail"])
    assert_equal CUR, data_schema, "the data was not touched"
    assert_equal "v1", @layout.current_release_id, "the previous release runs again"
    # and a backup that can't be made stops it before anything changes
    setup
    handed_over
    FileUtils.rm_rf(@config.path_for("storage.backup_dir"))
    File.write(@config.path_for("storage.backup_dir"), "not a directory")
    assert_nil supervisor.resume_migration
    assert_equal "failed", current["state"]
    assert_match(/pre-migration backup failed/, current["history"].last["detail"])
    assert_equal CUR, data_schema
  end

  def test_a_failure_part_way_stops_for_an_administrator_and_nothing_starts
    handed_over(steps: { CUR => "", CUR + 1 => "raise 'step two exploded'" })
    sup = supervisor
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, sup.resume_migration
    m = current
    assert_equal "intervention_required", m["state"]
    assert_equal CUR + 1, data_schema, "one step applied, never undone automatically"
    assert sup.state["intervention"]
    %w[v1 v2].each do |rel|
      assert_raises(YamiMUD::Deployment::Migration::Blocked) { YamiMUD::Deployment::Migration.gate!(@layout, running_release: rel) }
    end
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, supervisor.run, "the supervisor won't start anything"
    # the administrator decides; clearing records it (nothing is resumed or restored automatically)
    supervisor.clear_intervention!
    assert_equal "failed", current["state"]
    assert_match(/cleared by an administrator/, current["history"].last["detail"])
  end

  def test_engine_side_interruption_leaves_the_data_alone_and_is_recorded
    handed_over
    eng = YamiMUD::Deployment::Migration.read(@layout.engine_migration_path)
    YamiMUD::Deployment::Migration.transition!(@layout.engine_migration_path, eng.merge("state" => "preparing"), "preparing", "(crash before the stop)")
    FileUtils.rm_f(@layout.supervisor_migration_path)
    engine = YamiMUD::Engine.new(@config)
    # the old release starts again: the migration is recorded failed, the data untouched
    engine.boot!
    assert_equal "failed", current["state"]
    assert_match(/interrupted at preparing before the server stopped/, current["history"].last["detail"])
    assert_equal CUR, data_schema
    engine.shutdown!
  end

  # (1.0.2) offline tools never migrate managed data behind the deployment
  # system's back; with allow_startup_migration they do, as 1.0.0 did
  def test_offline_tools_never_migrate_managed_data
    path = File.join(@config.path_for("storage.data_dir"), "meta.json")
    File.write(path, JSON.generate({ "schema" => CUR - 1, "snapshot_seq" => 0 }))
    run = ->(*args) { Open3.capture2e(RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--config", @cfg_path, *args) }
    [["--migrate"], ["--fsck"]].each do |args|
      out, st = run.(*args)
      assert_equal YamiMUD::Deployment::Recovery::EXIT_BLOCKED, st.exitstatus, "#{args.join(' ')}: #{out}"
      assert_match(/migrated only through maintenance/, out)
      assert_equal CUR - 1, data_schema, "#{args.join(' ')} migrated managed data"
    end
    cfg = YAML.safe_load(File.read(@cfg_path))
    cfg["deployment"]["allow_startup_migration"] = true
    File.write(@cfg_path, YAML.dump(cfg))
    out, st = run.("--migrate")
    assert st.success?, out
    assert_equal CUR, data_schema
  end

  def test_an_ordinary_start_never_migrates_managed_data
    path = File.join(@config.path_for("storage.data_dir"), "meta.json")
    File.write(path, JSON.generate({ "schema" => CUR - 1, "snapshot_seq" => 0 }))
    err = assert_raises(YamiMUD::Deployment::Migration::Blocked) { YamiMUD::Engine.new(@config).boot! }
    assert_match(/runs only through maintenance/, err.message)
    assert_equal CUR - 1, data_schema, "nothing migrated"
  end
end
