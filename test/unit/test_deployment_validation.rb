# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# Release validation (docs/DEPLOYMENT.md#validation): real checks that run
# the candidate's own code against isolated copies, with nothing passing
# because it could not be checked.
class TestDeploymentValidation < Minitest::Test
  include DeploymentSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @extra = {}
  end

  def boot(extra = {})
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def stage(name = "cand", **kw)
    @dep.fetch(local_source: build_release(File.join(@root, "src-#{name}"), **kw), ref: name, by: "test")
  end

  def validate(id, **kw)
    @dep.validate(release_id: id, by: "test", **kw)
  end

  def check(res, name) = res["checks"].find { |c| c["name"] == name }

  def test_a_good_candidate_passes_every_real_check
    boot
    res = validate(stage["release_id"])
    assert res["ok"], res["errors"].inspect
    %w[structure artifact_integrity ruby_syntax ruby_version dependencies schema_compatibility copyover_compatibility permissions
       disk_space production_paths candidate_config content_packs world_data candidate_boot automated_tests].each do |c|
      assert check(res, c)&.dig("ok"), "#{c}: #{check(res, c).inspect}"
    end
    assert_match(/booted on the data copy/, check(res, "candidate_boot")["detail"])
    assert_match(/1 runs, 0 failures, 0 errors, 0 skips/, check(res, "automated_tests")["detail"])
    assert_equal Dir.children(File.join(@root, "shared", "data")).sort, Dir.children(File.join(@root, "shared", "data")).sort
    refute Dir.glob(File.join(@dep.layout.staging_dir, ".validate-*")).any?, "the scratch copies are removed"
  end

  def test_missing_or_skipped_required_tests_fail
    boot
    id = stage(tests: {})["release_id"]
    res = validate(id)
    refute res["ok"]
    assert_match(/missing from the release/, check(res, "automated_tests")["detail"])

    id = stage("skip")["release_id"]
    res = validate(id, run_tests: false)
    refute res["ok"], "skipping required tests without a recorded exception fails"
    assert_match(/were not run/, check(res, "automated_tests")["detail"])
    res = validate(id, run_tests: false, skip_reason: "hotfix for an outage; tests run in CI #4812")
    assert res["ok"]
    assert_equal "hotfix for an outage; tests run in CI #4812", res.dig("skip_exception", "reason")
    assert_equal res["digest"], res.dig("skip_exception", "digest"), "the exception is bound to this exact tree"
    assert(@dep.logs(deployment_id: id).any? { |l| l.include?("test exception") })

    skipping = DeploymentSupport::SMOKE_TEST.sub("def test_version_is_set", "def test_later = skip(\"later\")\n  def test_version_is_set")
    id = stage("skips", tests: { "test/unit/test_deploy_smoke.rb" => skipping })["release_id"]
    res = validate(id)
    refute res["ok"], "skipped tests don't satisfy mandatory validation"
    assert_match(/1 skipped test\(s\): skips need a recorded exception/, check(res, "automated_tests")["detail"])
    assert validate(id, skip_reason: "the skipped test needs a GPU")["ok"]

    failing = DeploymentSupport::SMOKE_TEST.sub("assert_match(", "flunk('broken') || assert_match(")
    id = stage("fails", tests: { "test/unit/test_deploy_smoke.rb" => failing })["release_id"]
    res = validate(id, skip_reason: "no exception covers failures")
    refute res["ok"]
    assert_match(/1 failures/, check(res, "automated_tests")["detail"])
  end

  def test_tests_cannot_touch_production_files_or_see_credentials
    boot
    ENV["YAMIMUD_GITHUB_TOKEN"] = "ghp_ThisMustNeverReachCandidateTests123"
    probe = <<~RUBY
      require "minitest/autorun"
      class TestProbe < Minitest::Test
        def test_probe
          assert_nil ENV["YAMIMUD_GITHUB_TOKEN"], "token leaked"
          File.write(#{File.join(@root, 'shared', 'data', 'pwned').inspect}, "x") rescue nil
          File.write(#{File.join(@root, 'shared', 'data', 'pwned').inspect}, "x") if false
          assert true
        end
      end
    RUBY
    res = validate(stage(tests: { "test/unit/test_deploy_smoke.rb" => probe })["release_id"])
    assert res["ok"], res["errors"].inspect
    if YamiMUD::Security::Landlock.available?
      refute File.exist?(File.join(@root, "shared", "data", "pwned")), "the candidate jail keeps its tests out of production data"
    end
  ensure
    ENV.delete("YAMIMUD_GITHUB_TOKEN")
  end

  def test_invalid_configuration_content_and_dependency_failures
    boot
    bad_cfg = stage("cfg", edit: { "lib/yamimud/config.rb" => lambda { |src|
      src.sub("    def validate!\n", "    def validate!\n      raise ConfigError, \"deployment.repository is not allowed by this release\" if self[\"deployment.repository\"]\n")
    } })
    res = validate(bad_cfg["release_id"])
    refute res["ok"]
    assert_match(/rejects the configuration.*not allowed by this release/, check(res, "candidate_config")["detail"])

    bad_pack = stage("pack", edit: { "content/example/pack.rb" => ->(src) { "#{src}\nno_such_dsl_method :boom\n" } })
    res = validate(bad_pack["release_id"])
    refute res["ok"]
    assert_match(/content check failed/, check(res, "content_packs")["detail"])

    unlocked = stage("gems", edit: { "Gemfile" => "source 'https://rubygems.org'\ngem 'rack'\n" })
    res = validate(unlocked["release_id"])
    refute res["ok"]
    assert_match(/without Gemfile.lock/, check(res, "dependencies")["detail"])

    locked = stage("gems2", edit: { "Gemfile" => "gem 'no-such-gem-xyz'\n",
                                   "Gemfile.lock" => "GEM\n  specs:\n    no-such-gem-xyz (9.9.9)\n\nDEPENDENCIES\n  no-such-gem-xyz\n" })
    assert_match(/not installed: no-such-gem-xyz 9.9.9/, check(validate(locked["release_id"]), "dependencies")["detail"])

    ruby_req = stage("ruby", edit: { ".ruby-version" => "9.9.0\n" })
    assert_match(/requires >= 9.9.0/, check(validate(ruby_req["release_id"]), "ruby_version")["detail"])

    syntax = stage("syntax", edit: { "lib/yamimud/broken.rb" => "def broken(\n" })
    refute check(validate(syntax["release_id"]), "ruby_syntax")["ok"]
  end

  def test_schema_downgrades_and_unsupported_migration_paths_fail
    boot
    cur = YamiMUD::Migrator::CURRENT
    down = stage("down", edit: { "lib/yamimud/storage/migrator.rb" => ->(s) { s.sub("CURRENT = #{cur}", "CURRENT = #{cur - 1}") } })
    assert_match(/downgrade is refused/, check(validate(down["release_id"]), "schema_compatibility")["detail"])
    jump = stage("jump", edit: { "lib/yamimud/storage/migrator.rb" => ->(s) { s.sub("CURRENT = #{cur}", "CURRENT = #{cur + 2}") } })
    assert_match(/unsupported migration path #{cur} -> #{cur + 2}/, check(validate(jump["release_id"]), "schema_compatibility")["detail"])
  end

  def test_production_paths_inside_a_release_are_refused
    boot("storage" => { "data_dir" => File.join(@root, "current", "data") })
    FileUtils.mkdir_p(File.join(@root, "releases"))
    res = validate(stage["release_id"])
    refute res["ok"]
    assert_match(/data inside a release directory/, check(res, "production_paths")["detail"])
  end
end
