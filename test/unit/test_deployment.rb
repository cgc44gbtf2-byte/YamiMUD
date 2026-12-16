# frozen_string_literal: true

require_relative "../test_helper"
require "rubygems/package"
require "zlib"
require "stringio"

class TestDeploymentUnit < Minitest::Test
  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: {
                                  "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
                                  "network" => { "host" => "127.0.0.1", "port" => 0 },
                                  "logging" => { "enabled" => false },
                                  "security" => { "landlock" => "off", "hash_workers" => 0 },
                                  "storage" => { "fsync" => false },
                                  "tls" => { "enabled" => false },
                                  "websocket" => { "enabled" => false },
                                  "deployment" => {
                                    "enabled" => true,
                                    "repository" => "acme/YamiMUD",
                                    "branch" => "main",
                                    "channel" => "stable",
                                    "require_tests" => false,
                                    "require_backup" => true,
                                    "base_dir" => @root
                                  }
                                })
    @engine = YamiMUD::Engine.new(@cfg).boot!
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def build_tar_gz(files_hash, wrapper: "acme-YamiMUD-abc1234/")
    io = StringIO.new
    Zlib::GzipWriter.wrap(io) do |gz|
      Gem::Package::TarWriter.new(gz) do |tar|
        files_hash.each do |rel, spec|
          content = spec.is_a?(Hash) ? spec[:content] : spec
          mode = spec.is_a?(Hash) && spec[:mode] ? spec[:mode] : 0o644
          if spec.is_a?(Hash) && spec[:symlink]
            tar.add_symlink("#{wrapper}#{rel}", spec[:symlink], 0o777)
          else
            tar.add_file_simple("#{wrapper}#{rel}", mode, content.bytesize) { |t| t.write(content) }
          end
        end
      end
    end
    io.string
  end

  def minimal_release_files(version: "1.0.1", schema: YamiMUD::Migrator::CURRENT, extra: {})
    {
      "bin/yamimud" => { content: "#!/usr/bin/env ruby\nputs 'ok'\n", mode: 0o755 },
      "lib/yamimud.rb" => "# frozen_string_literal: true\n",
      "lib/yamimud/version.rb" => "# frozen_string_literal: true\nmodule YamiMUD\n  VERSION = \"#{version}\"\nend\n",
      "lib/yamimud/storage/migrator.rb" => "# frozen_string_literal: true\nmodule YamiMUD\n  class Migrator\n    CURRENT = #{schema}\n  end\nend\n",
      "lib/yamimud/engine/copyover.rb" => "# frozen_string_literal: true\nmodule YamiMUD\n  class Engine\n    class Copyover\n      FORMAT = #{YamiMUD::Engine::Copyover::FORMAT}\n    end\n  end\nend\n",
      "content/example/pack.rb" => File.read(File.join(YamiMUD::ROOT, "content/example/pack.rb"))
    }.merge(extra)
  end

  def mock_client(tarball:, release_tag: "v1.0.1", commit: "deadbeef1234567890")
    transport = lambda do |_method, url, _headers, _body|
      if url.end_with?("/releases/latest")
        [200, {}, JSON.generate({
                                  "tag_name" => release_tag, "target_commitish" => commit,
                                  "name" => "Release #{release_tag}", "body" => "Bug fixes and improvements",
                                  "published_at" => "2026-12-16T00:00:00Z",
                                  "tarball_url" => "https://api.github.com/repos/acme/YamiMUD/tarball/#{release_tag}",
                                  "prerelease" => false
                                })]
      elsif url.include?("/releases?")
        [200, {}, JSON.generate([{ "tag_name" => release_tag, "target_commitish" => commit, "name" => release_tag, "body" => "Notes", "published_at" => "2026-12-16T00:00:00Z", "prerelease" => false }])]
      elsif url.include?("/tarball/")
        [200, {}, tarball]
      elsif url.include?("/compare/")
        [200, {}, JSON.generate({ "status" => "ahead", "ahead_by" => 2, "behind_by" => 0,
                                  "files" => [{ "filename" => "lib/yamimud/version.rb" }],
                                  "commits" => [{ "sha" => commit, "commit" => { "message" => "Bump version", "author" => { "name" => "Dev", "date" => "2026-12-16T00:00:00Z" } } }] })]
      else
        [404, {}, '{"message":"Not Found"}']
      end
    end
    YamiMUD::Deployment::GitHubClient.new(@cfg, layout: @engine.deployment.layout, transport: transport)
  end

  def test_classifier_categorizes_content_engine_and_migration
    c1 = YamiMUD::Deployment::Classifier.classify(files: ["content/example/pack.rb", "docs/README.md"])
    assert_equal "content", c1["category"]
    assert c1["live_reload_eligible"]
    assert_equal ["example"], c1["affected_packs"]

    c2 = YamiMUD::Deployment::Classifier.classify(files: ["lib/yamimud/commands/builtin/general.rb"], tls_enabled: true, tls_front_active: false)
    assert_equal "engine", c2["category"]
    assert c2["requires_copyover"]
    assert c2["tls_reconnect_required"]

    c3 = YamiMUD::Deployment::Classifier.classify(files: ["lib/yamimud/storage/migrator.rb"], current_schema: 10, target_schema: 11)
    assert_equal "migration", c3["category"]
    assert c3["requires_approval"]
    assert c3["requires_maintenance"]
    refute c3["copyover_safe"]
  end

  def test_github_discovery_staging_validation_and_checksum_mismatch
    tar = build_tar_gz(minimal_release_files(version: "1.0.1"))
    sha = Digest::SHA256.hexdigest(tar)
    dep = YamiMUD::Deployment::System.new(@engine, client: mock_client(tarball: tar))

    chk = dep.check(by: "admin")
    assert chk["update_available"]
    assert_equal "1.0.1", chk["version"]

    # Checksum mismatch must fail cleanly
    assert_raises(YamiMUD::ValidationError) do
      dep.fetch(by: "admin", expected_sha256: "0" * 64)
    end

    staged = dep.fetch(by: "admin", expected_sha256: sha)
    assert_equal "v1.0.1", staged["release_id"]
    assert File.executable?(File.join(staged["staged_dir"], "bin/yamimud"))

    val = dep.validate(by: "admin", run_tests: false)
    assert val["ok"], "expected valid release, got: #{val['errors'].inspect}"
  end

  def test_tarball_rejects_directory_traversal_and_symlinks
    bad_tar = build_tar_gz({ "../evil.rb" => "puts 1" }, wrapper: "")
    client = mock_client(tarball: bad_tar)
    tar_path = File.join(@root, "bad.tar.gz")
    File.binwrite(tar_path, bad_tar)
    assert_raises(YamiMUD::ValidationError) { client.extract_tarball!(tar_path, File.join(@root, "out1")) }

    sym_tar = build_tar_gz({ "lib/escape" => { symlink: "/etc/passwd" } })
    sym_path = File.join(@root, "sym.tar.gz")
    File.binwrite(sym_path, sym_tar)
    assert_raises(YamiMUD::ValidationError) { client.extract_tarball!(sym_path, File.join(@root, "out2")) }
  end

  def test_validation_rejects_syntax_error_schema_downgrade_and_failed_tests
    # 1. Syntax error
    bad_syntax_tar = build_tar_gz(minimal_release_files(extra: { "lib/yamimud/broken.rb" => "def broken(\n" }))
    dep1 = YamiMUD::Deployment::System.new(@engine, client: mock_client(tarball: bad_syntax_tar, release_tag: "v1.0.2"))
    dep1.fetch(by: "admin")
    v1 = dep1.validate(by: "admin", run_tests: false)
    refute v1["ok"]
    assert v1["errors"].any? { |e| e.include?("ruby_syntax") }

    # 2. Schema downgrade
    downgrade_tar = build_tar_gz(minimal_release_files(version: "1.0.3", schema: YamiMUD::Migrator::CURRENT - 1))
    dep2 = YamiMUD::Deployment::System.new(@engine, client: mock_client(tarball: downgrade_tar, release_tag: "v1.0.3"))
    dep2.fetch(by: "admin")
    v2 = dep2.validate(by: "admin", run_tests: false)
    refute v2["ok"]
    assert v2["errors"].any? { |e| e.include?("schema_compatibility") }

    # 3. Failing automated tests
    good_tar = build_tar_gz(minimal_release_files(version: "1.0.4"))
    dep3 = YamiMUD::Deployment::System.new(@engine, client: mock_client(tarball: good_tar, release_tag: "v1.0.4"),
                                           test_runner: ->(_dir) { { "ok" => false, "summary" => "1 failure" } })
    dep3.fetch(by: "admin")
    v3 = dep3.validate(by: "admin", run_tests: true)
    refute v3["ok"]
    assert v3["errors"].any? { |e| e.include?("automated_tests") }
  end

  def test_migration_requires_explicit_approval_and_failed_backup_aborts
    mig_tar = build_tar_gz(minimal_release_files(version: "1.1.0", schema: YamiMUD::Migrator::CURRENT + 1))
    dep = YamiMUD::Deployment::System.new(@engine, client: mock_client(tarball: mig_tar, release_tag: "v1.1.0"))
    dep.fetch(by: "admin")
    dep.validate(by: "admin", run_tests: false)

    # Refused without explicit approval
    err = assert_raises(YamiMUD::ValidationError) { dep.apply(by: "admin", skip_exec: true) }
    assert_match(/requires explicit approval/i, err.message)

    # Simulate backup failure: must abort before activating current
    @engine.backups.define_singleton_method(:snapshot!) { |*| raise YamiMUD::StorageError, "disk full" }
    assert_raises(YamiMUD::StorageError) { dep.apply(by: "admin", approve_migration: true, skip_exec: true) }
    assert_nil dep.layout.current_release_id
  end

  def test_rollback_refuses_incompatible_schema_and_crash_recovery_restores_last_known_good
    dep = @engine.deployment
    layout = dep.layout
    layout.ensure_directories!

    # Create two releases: v1.0.0 (schema CURRENT) and v1.0.1 (schema CURRENT), plus old v0.9.0 (schema CURRENT - 1)
    [["v1.0.0", YamiMUD::Migrator::CURRENT], ["v1.0.1", YamiMUD::Migrator::CURRENT], ["v0.9.0", YamiMUD::Migrator::CURRENT - 1]].each do |id, sc|
      dir = layout.release_path(id)
      FileUtils.mkdir_p(dir)
      minimal_release_files(version: id.sub(/\Av/, ""), schema: sc).each do |rel, spec|
        full = File.join(dir, rel)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, spec.is_a?(Hash) ? spec[:content] : spec)
      end
    end

    layout.activate!("v1.0.1")
    dep.journal.record_last_known_good!(release_id: "v1.0.0", version: "1.0.0", commit: "aaa", schema: YamiMUD::Migrator::CURRENT, path: layout.release_path("v1.0.0"))

    # Incompatible schema rollback must be refused without --confirm-data-loss
    assert_raises(YamiMUD::ValidationError) { dep.rollback(target_release_id: "v0.9.0", by: "admin", skip_exec: true) }
    assert_equal "v1.0.1", layout.current_release_id

    # Compatible rollback succeeds without touching player data
    res = dep.rollback(by: "admin", skip_exec: true)
    assert res["ok"]
    assert_equal "v1.0.0", layout.current_release_id

    # Crash recovery during an in-flight activation restores previous release
    layout.activate!("v1.0.1")
    dep.journal.start_transaction!(id: "dep-crash", target: { "release_id" => "v1.0.1" }, previous_release: "v1.0.0", by: "admin", category: "engine")
    dep.journal.transition!("activating", detail: "simulating crash")
    assert_equal "rolled_back", dep.recover_interrupted!
    assert_equal "v1.0.0", layout.current_release_id
  end

  def test_concurrent_deployment_lock_and_credential_protection
    dep = @engine.deployment
    # Concurrent lock refusal
    dep.layout.with_lock(what: "first deploy") do
      err = assert_raises(YamiMUD::Error) { dep.layout.with_lock(what: "second deploy") { nil } }
      assert_match(/already in progress/i, err.message)
    end

    # Unapproved URL rejected
    assert_raises(YamiMUD::ValidationError) do
      YamiMUD::Deployment::ConfigHelpers.validate_url!("https://evil.example.com/repo.tar.gz", @cfg)
    end
    assert_raises(YamiMUD::ValidationError) do
      YamiMUD::Deployment::ConfigHelpers.validate_url!("http://api.github.com/repos/acme/YamiMUD", @cfg)
    end

    # Token redaction in config_view & logs
    secret = "ghp_SuperSecretTokenValue1234567890"
    ENV["YAMIMUD_GITHUB_TOKEN"] = secret
    begin
      cfg_view = dep.config_view
      refute_includes JSON.generate(cfg_view), secret
      assert_equal true, cfg_view["token_configured"]

      dep.journal.append_log("sec-test", "Authorization: Bearer #{secret}", secrets: [secret])
      logs = dep.logs(deployment_id: "sec-test")
      refute logs.any? { |l| l.include?(secret) }
      assert logs.any? { |l| l.include?("[REDACTED]") }
    ensure
      ENV.delete("YAMIMUD_GITHUB_TOKEN")
    end
  end
end
