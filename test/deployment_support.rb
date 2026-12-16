# frozen_string_literal: true

require "rubygems/package"
require "zlib"
require "stringio"
require "yaml"

# Helpers for deployment tests (docs/DEPLOYMENT.md): real candidate releases
# built from this engine's own tree (so validation really runs them),
# archives (good, malformed, oversized), a GitHub transport double, and a
# server configuration with production paths under shared/.
module DeploymentSupport
  ENGINE_FILES = %w[bin lib content Rakefile].freeze
  SMOKE_TEST = <<~RUBY
    # frozen_string_literal: true

    require "minitest/autorun"
    require "yamimud/version"

    class TestDeploySmoke < Minitest::Test
      def test_version_is_set = assert_match(/\\A\\d+\\.\\d+/, YamiMUD::VERSION)
    end
  RUBY

  # A release tree: this engine, at another version, with a smoke test.
  # edit: {rel_path => content | ->(old) { new }}.
  def build_release(dir, version: "1.0.1", edit: {}, tests: { "test/unit/test_deploy_smoke.rb" => SMOKE_TEST })
    FileUtils.mkdir_p(dir)
    ENGINE_FILES.each { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, d), dir) if File.exist?(File.join(YamiMUD::ROOT, d)) }
    tests.each do |rel, body|
      FileUtils.mkdir_p(File.join(dir, File.dirname(rel)))
      File.write(File.join(dir, rel), body)
    end
    vfile = File.join(dir, "lib/yamimud/version.rb")
    File.write(vfile, File.read(vfile).sub(/VERSION = "[^"]+"/, "VERSION = \"#{version}\""))
    edit.each do |rel, change|
      path = File.join(dir, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, change.respond_to?(:call) ? change.call(File.exist?(path) ? File.read(path) : "") : change)
    end
    Dir.glob(File.join(dir, "bin", "*")).each { |f| File.chmod(0o755, f) }
    dir
  end

  def tar_gz(files, wrapper: "acme-YamiMUD-abc1234")
    io = StringIO.new
    Zlib::GzipWriter.wrap(io) do |gz|
      Gem::Package::TarWriter.new(gz) do |tar|
        files.each do |rel, spec|
          name = wrapper ? "#{wrapper}/#{rel}" : rel
          if spec.is_a?(Hash) && spec[:symlink]
            tar.add_symlink(name, spec[:symlink], 0o777)
          elsif spec.is_a?(Hash) && spec[:dir]
            tar.mkdir(name, 0o755)
          else
            content = spec.is_a?(Hash) ? spec[:content] : spec
            tar.add_file_simple(name, spec.is_a?(Hash) && spec[:mode] ? spec[:mode] : 0o644, content.bytesize) { |t| t.write(content) }
          end
        end
      end
    end
    io.string
  end

  def tar_dir(dir, wrapper: "acme-YamiMUD-deadbee")
    files = {}
    Dir.glob("**/*", base: dir).sort.each do |rel|
      full = File.join(dir, rel)
      files[rel] = { content: File.binread(full), mode: File.stat(full).mode & 0o777 } if File.file?(full)
    end
    tar_gz(files, wrapper: wrapper)
  end

  # A GitHub double: releases/latest, tags resolved to commits, tarballs.
  def github_transport(tarball:, tag: "v1.0.1", commit: "deadbee" + "0" * 33, calls: nil)
    lambda do |_method, url, _headers, _body|
      calls&.<< url
      if url.end_with?("/releases/latest") || url.include?("/releases/tags/")
        [200, {}, JSON.generate({ "tag_name" => tag, "target_commitish" => "main", "name" => "Release #{tag}",
                                  "body" => "Release #{tag} notes", "published_at" => "2026-12-16T00:00:00Z",
                                  "tarball_url" => "https://api.github.com/repos/acme/YamiMUD/tarball/#{tag}" })]
      elsif url.include?("/releases?")
        [200, {}, JSON.generate([{ "tag_name" => tag, "target_commitish" => "main", "name" => tag, "body" => "Notes",
                                   "published_at" => "2026-12-16T00:00:00Z" }])]
      elsif url.include?("/commits/")
        [200, {}, JSON.generate({ "sha" => commit, "commit" => { "message" => "Release #{tag}" } })]
      elsif url.include?("/tarball/")
        url.include?(commit) ? [200, {}, tarball] : [404, {}, "{}"]
      else
        [404, {}, '{"message":"Not Found"}']
      end
    end
  end

  # Production layout under root: shared/data, shared/backups, logs.
  def deployment_config(root, extra = {})
    base = {
      "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall", "content_dir" => File.join(root, "content") },
      "network" => { "host" => "127.0.0.1", "port" => 0 },
      "logging" => { "enabled" => false, "stdout" => false, "file" => File.join(root, "shared", "logs", "yamimud.log"),
                     "audit_file" => File.join(root, "shared", "logs", "audit.log") },
      "metrics" => { "file" => File.join(root, "shared", "logs", "metrics.json") },
      "security" => { "landlock" => "off", "hash_workers" => 0 },
      "storage" => { "fsync" => false, "data_dir" => File.join(root, "shared", "data"),
                     "backup_dir" => File.join(root, "shared", "backups"), "fallback_dir" => File.join(root, "shared", "fallback") },
      "tls" => { "enabled" => false }, "websocket" => { "enabled" => false },
      "deployment" => { "enabled" => true, "repository" => "acme/YamiMUD", "branch" => "main", "channel" => "stable",
                        "require_tests" => true, "test_files" => ["test/unit/test_deploy_smoke.rb"], "require_backup" => true,
                        "base_dir" => root, "health_check_timeout" => 2, "min_disk_mb" => 1, "register_baseline" => false }
    }
    YamiMUD::Config.deep_merge(base, extra)
  end

  def wait_ops(engine, timeout: 240)
    assert engine.deployment.operations.wait_all(timeout: timeout), "deployment operations did not finish in #{timeout}s"
  end

  BUSY = %w[preparing backing_up saving activating copyover rolling_back].freeze

  # Runs the loop until the deployment in progress has settled: its
  # background preparation, activation (and, in-process, the activation
  # thread) done, i.e. not in a preparation/activation state any more.
  def settle(engine, timeout: 120)
    dep = engine.deployment
    pump_until(engine, timeout: timeout) { !dep.operations.busy? && !BUSY.include?(dep.journal.current&.dig("state")) }
  end

  # The deployment in flight, or the last one finished.
  def outcome(engine) = engine.deployment.journal.current || engine.deployment.history(limit: 1).first

  def detail_of(entry) = Array(entry && entry["steps"]).map { |x| x["detail"] }.join("\n")

  # Runs the loop's scheduler and completions until the block is true.
  def pump_until(engine, timeout: 30)
    deadline = Time.now + timeout
    until yield
      raise "timed out waiting" if Time.now > deadline

      engine.completions.drain
      engine.scheduler.run_due
      sleep 0.05
    end
  end
end
