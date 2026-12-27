# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# (1.0.27) What stood in the way of a first in-place update of an ordinary
# installation (one folder, the bundled configuration, run as root):
# docs/DEPLOYMENT.md#first-update.
class TestDeploymentFirstUpdate < Minitest::Test
  include DeploymentSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def config(extra = {}) = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))

  def boot(extra = {})
    @cfg = config(extra)
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
  end

  def tests_check(res) = res["checks"].find { |c| c["name"] == "automated_tests" }

  def test_auto_content_follows_the_release_only_under_a_supervisor
    cfg = config("game" => { "content_dir" => "auto" })
    own = File.join(@root, "content")
    assert_equal own, cfg.path_for("game.content_dir")
    sup = YamiMUD::Deployment::Supervisor.new(cfg, out: StringIO.new)
    assert_equal own, cfg.path_for("game.content_dir"), "no release yet"
    rel = File.join(sup.layout.releases_dir, "r1")
    FileUtils.mkdir_p(File.join(rel, "content"))
    FileUtils.ln_s(rel, sup.layout.current_link)
    managed = File.join(sup.layout.current_link, "content")
    assert_equal managed, cfg.path_for("game.content_dir")
    assert_equal managed, sup.child_env[YamiMUD::Config::MANAGED_CONTENT_ENV], "and its servers are told"

    # what a server or an offline step sees
    child = config("game" => { "content_dir" => "auto" })
    assert_equal own, child.path_for("game.content_dir")
    ENV[YamiMUD::Config::MANAGED_CONTENT_ENV] = managed
    assert_equal managed, child.path_for("game.content_dir")
    ENV[YamiMUD::Config::MANAGED_CONTENT_ENV] = Dir.tmpdir
    assert_equal own, child.path_for("game.content_dir"), "never outside this installation"
    ENV[YamiMUD::Config::MANAGED_CONTENT_ENV] = managed
    assert_equal own, config("game" => { "content_dir" => "content" }).path_for("game.content_dir"), "a folder named is that folder"
  ensure
    ENV.delete(YamiMUD::Config::MANAGED_CONTENT_ENV)
  end

  def test_the_bundled_configurations_use_it
    %w[yamimud ashen_dominion].each do |n|
      c = YAML.safe_load(File.read(File.join(YamiMUD::ROOT, "config", "#{n}.yml")))
      assert_equal "auto", c.dig("game", "content_dir"), n
      assert_equal [], c.dig("deployment", "test_files"), n
    end
  end

  # As root File.writable? says yes to what the sandbox refuses.
  def test_content_the_server_cannot_write_is_refused_before_anything_starts
    boot
    rel = build_release(File.join(@root, "rel"), edit: { "content/example/extra.rb" => "# new\n" })
    t = YamiMUD::Content::Transaction.new(@engine, new_root: rel, changes: { "changed" => ["example"] })
    assert_empty t.conflicts
    assert_empty Dir.glob(File.join(@root, "content", ".yamimud-write-check*"), File::FNM_DOTMATCH), "the probe is gone"
    real = Dir.method(:mkdir)
    cd = File.join(@root, "content")
    Dir.define_singleton_method(:mkdir) { |d, *a| d.start_with?(cd) ? raise(Errno::EACCES, d) : real.call(d, *a) }
    begin
      assert_match(/can't write to the content directory .*current\/content.*validate the release again/m, t.conflicts.join)
    ensure
      Dir.define_singleton_method(:mkdir, real)
    end
  end

  def test_only_what_reads_and_writes_saved_data_makes_a_migration
    c = ->(files, **kw) { YamiMUD::Deployment::Classifier.classify(files: files, **kw) }
    %w[combat gear economy].each do |m|
      r = c.(["lib/yamimud/#{m}/schema.rb"])
      assert_equal "engine", r["category"], m
      refute r["requires_approval"]
    end
    %w[storage/migrator storage/store storage/journal world/persistence accounts/player_store].each do |f|
      assert_equal "migration", c.(["lib/yamimud/#{f}.rb"])["category"], f
    end
    cur = YamiMUD::Migrator::CURRENT
    r = c.(["lib/yamimud/combat/schema.rb"], current_schema: cur, target_schema: cur + 1)
    assert_equal "migration", r["category"], "a new data format always is one"
    assert r["requires_approval"]
  end

  def test_a_release_brings_its_own_short_list_of_tests
    boot("deployment" => { "test_files" => [] })
    slow = "require 'minitest/autorun'\nclass TestSlow < Minitest::Test\n  def test_x = flunk('not in the list')\nend\n"
    tests = { "test/unit/test_deploy_smoke.rb" => SMOKE_TEST, "test/unit/test_slow.rb" => slow,
              "test/deployment_tests.txt" => "# short\ntest/unit/test_deploy_smoke.rb  # one\n\n" }
    id = @dep.fetch(local_source: build_release(File.join(@root, "a"), tests: tests), ref: "a", by: "t")["release_id"]
    res = @dep.validate(release_id: id, by: "t")
    assert res["ok"], res["errors"].inspect
    assert_match(/1 runs, 0 failures.*1 file/, tests_check(res)["detail"])

    # an empty list, or one naming a file that isn't there, is no pass
    { "b" => "# nothing\n", "c" => "test/unit/test_gone.rb\n" }.each do |name, list|
      id = @dep.fetch(local_source: build_release(File.join(@root, name), tests: tests.merge("test/deployment_tests.txt" => list)), ref: name, by: "t")["release_id"]
      res = @dep.validate(release_id: id, by: "t")
      refute res["ok"], name
      assert_match(/names no tests|missing from the release/, tests_check(res)["detail"])
    end
  end

  def test_the_list_this_release_ships_is_real
    files = File.readlines(File.join(YamiMUD::ROOT, "test", "deployment_tests.txt")).map { |l| l.sub(/#.*/, "").strip }.reject(&:empty?)
    assert_operator files.size, :>=, 8
    files.each { |f| assert File.file?(File.join(YamiMUD::ROOT, f)), f }
  end
end
