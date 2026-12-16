# frozen_string_literal: true

require "open3"
require "rbconfig"
require "yaml"

module YamiMUD
  module Deployment
    # Validates a staged release in isolation. Nothing here passes because
    # it could not be checked: a check that can't run fails, with why.
    #
    # Static checks of the tree:
    #   structure, artifact integrity, Ruby syntax, engine version, Ruby
    #   requirement, dependencies (Gemfile / Gemfile.lock), data schema and
    #   migration path, copyover format, file permissions, disk space, and
    #   that production paths stay outside every release.
    # Checks that run the candidate's own code, in a scratch copy with a
    # scrubbed environment (no credentials), in its own process group with a
    # timeout, and inside a Landlock jail when the kernel has one (it can
    # read only its scratch copy and write only there):
    #   candidate_config   the candidate loads the production configuration
    #   content_packs      the candidate's strict content check
    #   world_data         the candidate's fsck on a copy of the production
    #                      data (migrating the copy first when it would)
    #   candidate_boot     the candidate boots on that copy and reports
    #   automated_tests    its tests; missing tests, failures, errors and
    #                      skips fail, unless an administrator recorded an
    #                      exception for this exact tree
    class Validator
      REQUIRED_FILES = %w[
        bin/yamimud
        lib/yamimud.rb
        lib/yamimud/version.rb
        lib/yamimud/config.rb
        lib/yamimud/storage/migrator.rb
        lib/yamimud/engine/copyover.rb
      ].freeze
      SUMMARY = /(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips/

      attr_reader :config, :layout

      # engine: optional (the legacy constructor); config and layout are
      # what validation needs, so a background worker validates without an
      # engine.
      def initialize(engine_or_config, layout)
        @config = engine_or_config.is_a?(Config) ? engine_or_config : engine_or_config.config
        @layout = layout
      end

      def activator = @activator ||= Activator.new(@config, @layout)

      # run_tests: nil (as configured), true, false (a skip request).
      # skip_reason: the administrator's recorded exception allowing tests
      # to be skipped or to skip some (bound to this tree's digest).
      def validate(staged_dir:, release_meta: {}, run_tests: nil, test_runner: nil, skip_reason: nil, cancel: nil, progress: nil)
        checks = []
        errors = []
        warnings = []
        add = lambda do |name, ok, detail, severity: :error|
          checks << { "name" => name, "ok" => ok ? true : false, "detail" => detail }
          progress&.call("#{name}: #{ok ? 'ok' : 'FAILED'}")
          (severity == :warn ? warnings : errors) << "#{name}: #{detail}" unless ok
        end
        manifest = Manifest.compute(staged_dir)
        facts = Activator.release_facts(staged_dir)

        missing = REQUIRED_FILES.reject { |f| File.file?(File.join(staged_dir, f)) }
        add.("structure", missing.empty?, missing.empty? ? "all required engine files present" : "missing #{missing.join(', ')}")
        integrity(release_meta, manifest, add)
        syntax = check_ruby_syntax(staged_dir)
        add.("ruby_syntax", syntax.empty?, syntax.empty? ? "all Ruby files compile" : "#{syntax.size} syntax error(s): #{syntax.first(3).join('; ')}")
        add.("engine_version", !facts["version"].nil?, facts["version"] ? "candidate #{facts['version']} (running #{YamiMUD::VERSION})" : "VERSION not found")
        add.("ruby_version", *ruby_requirement(staged_dir))
        add.("dependencies", *dependencies(staged_dir))
        schema_ok, schema_detail = schema_check(staged_dir, facts)
        add.("schema_compatibility", schema_ok, schema_detail)
        co_ok = facts["copyover_format"] == Engine::Copyover::FORMAT
        add.("copyover_compatibility", co_ok,
             co_ok ? "copyover format #{facts['copyover_format']}" : "copyover format #{facts['copyover_format'].inspect} (running #{Engine::Copyover::FORMAT}): a hot reboot can't hand sessions over")
        add.("permissions", *check_permissions(staged_dir))
        add.("disk_space", *check_disk_space(manifest["bytes"]))
        add.("production_paths", *stable_paths)
        if ConfigHelpers.running_as_root?
          add.("non_root", false, "running as root is discouraged for production deployments", severity: :warn)
        end

        tests = nil
        if errors.empty?
          candidate_checks(staged_dir, add, cancel: cancel, progress: progress)
          tests = tests_check(staged_dir, run_tests, test_runner, skip_reason, manifest["digest"], add, cancel: cancel)
        else
          tests = { "ok" => false, "skipped" => true, "summary" => "not run: earlier checks failed" }
          add.("automated_tests", false, "not run: earlier checks failed")
        end

        {
          "ok" => errors.empty?,
          "digest" => manifest["digest"],
          "files" => manifest["files"],
          "candidate_version" => facts["version"],
          "candidate_schema" => facts["schema"],
          "running_schema" => current_data_schema,
          "checks" => checks,
          "errors" => errors,
          "warnings" => warnings,
          "tests" => tests,
          "skip_exception" => tests && tests["exception"],
          "validated_at" => Time.now.utc.iso8601
        }
      end

      # statvfs(3) through Fiddle (no subprocess: a sandboxed server may run
      # only Ruby). nil when it can't be read.
      def self.free_bytes(path)
        require "fiddle"
        @statvfs ||= Fiddle::Function.new(Fiddle.dlopen(nil)["statvfs"], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
        buf = Fiddle::Pointer.malloc(256, Fiddle::RUBY_FREE)
        return nil unless @statvfs.call(path.to_s, buf).zero?

        frsize, _blocks, _bfree, bavail = buf[8, 32].unpack("Q4")
        frsize * bavail
      rescue Fiddle::DLError, StandardError
        nil
      end

      def extract_constant(path, pattern)
        return nil unless File.file?(path)

        m = File.read(path, encoding: "utf-8").match(pattern)
        m && m[1]
      rescue StandardError
        nil
      end

      # The production data's schema as it is on disk (never assumed).
      def current_data_schema = activator.data_schema || Migrator::CURRENT

      private

      def integrity(meta, manifest, add)
        if meta["expected_sha256"] && !meta["expected_sha256"].to_s.empty?
          ok = meta["artifact_sha256"].to_s.downcase == meta["expected_sha256"].to_s.downcase
          add.("artifact_integrity", ok, ok ? "archive SHA-256 verified" : "archive SHA-256 mismatch")
        elsif meta["digest"] && meta["digest"] != manifest["digest"]
          add.("artifact_integrity", false, "the staged tree changed since it was fetched (#{Manifest.changes(meta['manifest'] || {}, meta['staged_dir'] || '.').first(3).join(', ')})")
        else
          what = meta["commit"] ? "commit #{meta['commit'].to_s[0, 12]}" : "local source"
          add.("artifact_integrity", true, "#{what}; tree #{manifest['digest'][0, 12]} (#{manifest['files']} files)")
        end
      end

      def check_ruby_syntax(dir)
        bad = []
        Dir.glob(File.join(dir, "{lib,bin,content,test}", "**", "*.rb")).each do |f|
          RubyVM::InstructionSequence.compile_file(f)
        rescue SyntaxError => e
          bad << "#{f.delete_prefix("#{dir}/")}: #{e.message.lines.first.to_s.strip}"
        end
        bad
      end

      # The candidate's own statement of the Ruby it needs (RUBY_REQUIREMENT
      # in version.rb, the Gemfile's `ruby`, or .ruby-version), else the
      # configured minimum.
      def ruby_requirement(dir)
        req = extract_constant(File.join(dir, "lib/yamimud/version.rb"), /RUBY_REQUIREMENT\s*=\s*"([^"]+)"/)
        req ||= extract_constant(File.join(dir, "Gemfile"), /^\s*ruby\s+["']([^"']+)["']/)
        if req.nil? && File.file?(File.join(dir, ".ruby-version"))
          v = File.read(File.join(dir, ".ruby-version")).strip.sub(/\Aruby-/, "")
          req = ">= #{v}" unless v.empty?
        end
        source = req ? "the candidate requires #{req}" : "configured minimum"
        req ||= ">= #{@config['deployment.min_ruby_version'] || '3.1.0'}"
        ok = Gem::Requirement.new(req.split(",").map(&:strip)).satisfied_by?(Gem::Version.new(RUBY_VERSION))
        [ok, "Ruby #{RUBY_VERSION}; #{source} (#{req})"]
      rescue ArgumentError, Gem::Requirement::BadRequirementError => e
        [false, "unreadable Ruby requirement: #{e.message}"]
      end

      # Without a Gemfile the release is pure stdlib (checked for real by
      # the candidate boot). With one, it must be locked, and every locked
      # gem must be installed here at that version.
      def dependencies(dir)
        gemfile = File.join(dir, "Gemfile")
        lock = File.join(dir, "Gemfile.lock")
        return [true, "no Gemfile: standard library only (the candidate boot confirms it)"] unless File.file?(gemfile) || File.file?(lock)
        return [false, "Gemfile without Gemfile.lock: dependencies are not pinned"] unless File.file?(lock)

        specs = []
        in_specs = false
        File.foreach(lock) do |line|
          in_specs = true if line.start_with?("  specs:")
          in_specs = false if line.strip.empty? || line.match?(/\A[A-Z]/)
          specs << [Regexp.last_match(1), Regexp.last_match(2)] if in_specs && line =~ /\A {4}([A-Za-z0-9_.-]+) \(([^)\s]+)/
        end
        missing = specs.reject do |name, ver|
          Gem::Specification.find_by_name(name, ver.sub(/-.*\z/, ""))
        rescue Gem::MissingSpecError, Gem::MissingSpecVersionError
          false
        end
        return [true, "#{specs.size} locked gem(s) installed"] if missing.empty?

        [false, "locked gem(s) not installed: #{missing.map { |n, v| "#{n} #{v}" }.first(8).join(', ')}"]
      end

      # The candidate's schema against the data on disk: never older; newer
      # only along migration steps the candidate actually has.
      def schema_check(dir, facts)
        cand = facts["schema"]
        data = activator.data_schema
        return [false, "candidate schema can't be read"] unless cand
        return [false, "production data schema can't be read"] unless data
        return [false, "candidate schema #{cand} is older than the production data (#{data}): a downgrade is refused"] if cand < data
        return [true, "schema #{cand} matches the production data"] if cand == data

        src = File.read(File.join(dir, "lib/yamimud/storage/migrator.rb"), encoding: "utf-8")
        steps = src.scan(/^\s*(\d+)\s*=>\s*(?:lambda|->)/).flatten.map(&:to_i)
        need = (data...cand).to_a
        gaps = need - steps
        return [false, "unsupported migration path #{data} -> #{cand}: no step for #{gaps.join(', ')}"] unless gaps.empty?

        [true, "migration #{data} -> #{cand} (steps #{need.join(', ')}): needs maintenance"]
      rescue SystemCallError => e
        [false, "migrator unreadable: #{e.message}"]
      end

      def check_permissions(dir)
        launcher = File.join(dir, "bin", "yamimud")
        return [false, "bin/yamimud is not executable"] unless File.file?(launcher) && File.executable?(launcher)

        bad = []
        Manifest.walk(File.realpath(dir), "") do |rel, _full, st|
          bad << "#{rel} is world-writable" if (st.mode & 0o002).positive?
          bad << "#{rel} is setuid/setgid" if (st.mode & 0o6000).positive?
          bad << "#{rel} is not owned by this user" if st.uid != Process.euid
        end
        bad.empty? ? [true, "launcher executable; no world-writable, setuid or foreign-owned files"] : [false, bad.first(5).join("; ")]
      end

      def check_disk_space(release_bytes)
        min_mb = (@config["deployment.min_disk_mb"] || 50).to_i
        return [true, "disk space check disabled (deployment.min_disk_mb: 0)"] if min_mb <= 0

        avail_kb = self.class.free_bytes(@layout.deployment_dir)&./(1024)
        return [false, "free disk space could not be determined"] unless avail_kb&.positive?

        need_mb = min_mb + (release_bytes.to_i / 1_048_576) * 2
        avail_mb = avail_kb / 1024
        [avail_mb >= need_mb, "#{avail_mb} MB free (needs #{need_mb} MB: #{min_mb} MB margin plus room for the release)"]
      rescue SystemCallError => e
        [false, "free disk space could not be determined (#{e.message})"]
      end

      # Production data and configuration must not live inside a release
      # (activating another release would leave them behind).
      def stable_paths
        rel = File.expand_path(@layout.releases_dir)
        cur = File.expand_path(@layout.current_link)
        paths = { "data" => @config.path_for("storage.data_dir"), "backups" => @config.path_for("storage.backup_dir"),
                  "config" => @config.path && File.expand_path(@config.path) }
        inside = paths.select do |_, p|
          next false unless p

          e = File.expand_path(p)
          e.start_with?("#{rel}/", "#{cur}/") || e == cur
        end
        return [true, "data, backups and configuration live outside the releases"] if inside.empty?

        [false, "#{inside.keys.join(', ')} inside a release directory (#{inside.values.first}); move them under shared/ first"]
      end

      # -- running the candidate -------------------------------------------------

      def scratch_root = File.join(@layout.staging_dir, ".validate-#{Process.pid}-#{SecureRandom.hex(3)}")

      def candidate_checks(staged_dir, add, cancel:, progress:)
        scratch = scratch_root
        cand = File.join(scratch, "release")
        FileUtils.mkdir_p(scratch, mode: 0o700)
        FileUtils.cp_r(staged_dir, cand)
        data = File.join(scratch, "data")
        copy_data(data)
        cfg = File.join(scratch, "config.yml")
        File.write(cfg, YAML.dump(isolated_config(scratch, cand)))
        timeout = (@config["deployment.validation.timeout"] || 180).to_i
        jail = { scratch => :write }
        run = lambda do |*args|
          Sandbox.run([RbConfig.ruby, File.join(cand, "bin", "yamimud"), "--config", cfg, "--root", scratch, *args],
                      chdir: scratch, timeout: timeout, jail: jail, cancel: cancel, env: { "HOME" => scratch, "TMPDIR" => File.join(scratch, "tmp") })
        end
        FileUtils.mkdir_p(File.join(scratch, "tmp"))

        r = run.("--check-config")
        add.("candidate_config", r.ok?, r.ok? ? "the candidate accepts the production configuration (#{r.stdout.strip})" : "the candidate rejects the configuration: #{tail(r)}")
        return unless r.ok?

        progress&.call("candidate content check")
        r = run.("--check-content", "--strict")
        add.("content_packs", r.ok?, r.ok? ? "strict content check passed (#{r.stdout.lines.last.to_s.strip})" : "content check failed: #{tail(r)}")
        progress&.call("candidate fsck on a copy of the data")
        r = run.("--fsck")
        add.("world_data", r.ok?, r.ok? ? "the candidate reads (and if needed migrates) a copy of the production data: fsck clean" : "fsck on the data copy failed: #{tail(r)}")
        progress&.call("candidate boot")
        r = run.("--boot-check")
        add.("candidate_boot", r.ok?, r.ok? ? "the candidate booted on the data copy: #{r.stdout.lines.last.to_s.strip}" : "the candidate failed to boot: #{tail(r)}")
      ensure
        Manifest.remove_tree!(scratch) if scratch && File.directory?(scratch) && !@config["deployment.validation.keep_scratch"]
      end

      def tail(r)
        return "timed out" if r.timed_out
        return "cancelled" if r.cancelled

        r.output.lines.reject { |l| l.strip.empty? }.last(4).join(" | ").strip[0, 600]
      end

      def copy_data(dest)
        src = @config.path_for("storage.data_dir")
        FileUtils.mkdir_p(dest, mode: 0o700)
        return unless File.directory?(src)

        Dir.each_child(src) do |c|
          next if [Engine::LOCK, "running.pid", "copyover.json"].include?(c) || c.start_with?(".deployment-probe")

          FileUtils.cp_r(File.join(src, c), dest)
        end
      end

      # The production configuration, with every path and listener moved
      # into the scratch area (no production file is reachable from it).
      def isolated_config(scratch, cand)
        base = Marshal.load(Marshal.dump(@config.data))
        content = assemble_content(scratch, cand)
        over = {
          "storage" => { "data_dir" => File.join(scratch, "data"), "backup_dir" => File.join(scratch, "backups"),
                         "fallback_dir" => File.join(scratch, "fallback"), "fsync" => false },
          "logging" => { "file" => File.join(scratch, "log", "server.log"), "audit_file" => File.join(scratch, "log", "audit.log"),
                         "stdout" => false },
          "metrics" => { "file" => File.join(scratch, "log", "metrics.json"), "http" => { "enabled" => false } },
          "network" => { "host" => "127.0.0.1", "port" => 0 },
          "tls" => { "enabled" => false }, "websocket" => { "enabled" => false }, "studio" => { "enabled" => false },
          "deployment" => { "enabled" => false }, "security" => { "landlock" => "off", "hash_workers" => 0 },
          # (pins are the deployment's own check: new digests need approval at apply)
          "game" => { "content_dir" => content, "content_pinning" => "off" }
        }
        Config.deep_merge(base, over)
      end

      # The content the server would load after the deployment: the
      # production packs (custom packs included), with the candidate's own
      # packs over them.
      def assemble_content(scratch, cand)
        dest = File.join(scratch, "content")
        FileUtils.mkdir_p(dest)
        prod = @config.path_for("game.content_dir")
        if prod && File.directory?(prod)
          Dir.each_child(prod) do |c|
            src = File.join(prod, c)
            FileUtils.cp_r(src, dest) if File.directory?(src) && !c.include?(".deploy-")
          end
        end
        cdir = File.join(cand, "content")
        if File.directory?(cdir)
          Dir.each_child(cdir) do |c|
            FileUtils.rm_rf(File.join(dest, c))
            FileUtils.cp_r(File.join(cdir, c), dest)
          end
        end
        dest
      end

      # -- tests -------------------------------------------------------------

      def tests_check(staged_dir, run_tests, test_runner, skip_reason, digest, add, cancel:)
        required = @config["deployment.require_tests"] != false
        if run_tests == false || !required
          if required && skip_reason.to_s.strip.empty?
            add.("automated_tests", false, "tests are required (deployment.require_tests) and were not run; record an exception to skip them")
            return { "ok" => false, "skipped" => true, "summary" => "required tests not run" }
          end
          ex = required ? { "reason" => skip_reason.to_s.strip[0, 300], "digest" => digest, "at" => Time.now.utc.iso8601 } : nil
          detail = required ? "skipped by recorded exception: #{ex['reason']}" : "not required (deployment.require_tests: false)"
          add.("automated_tests", true, detail)
          return { "ok" => true, "skipped" => true, "summary" => detail, "exception" => ex }
        end
        res = test_runner ? test_runner.call(staged_dir) : run_staged_tests(staged_dir, cancel: cancel)
        res = res.transform_keys(&:to_s)
        if res["ok"] && res["skips"].to_i.positive?
          if skip_reason.to_s.strip.empty?
            res = res.merge("ok" => false, "summary" => "#{res['summary']} (#{res['skips']} skipped test(s): skips need a recorded exception)")
          else
            res["exception"] = { "reason" => skip_reason.to_s.strip[0, 300], "digest" => digest, "at" => Time.now.utc.iso8601 }
          end
        end
        add.("automated_tests", res["ok"], res["summary"].to_s)
        res
      end

      def run_staged_tests(staged_dir, cancel: nil)
        timeout = (@config["deployment.test_timeout"] || 120).to_i.clamp(5, 3600)
        selector = Array(@config["deployment.test_files"]).map(&:to_s).reject(&:empty?)
        files = if selector.empty?
                  Dir.glob("test/unit/test_*.rb", base: staged_dir).sort
                else
                  missing = selector.reject { |rel| File.file?(@layout.safe_join!(staged_dir, rel)) }
                  return { "ok" => false, "summary" => "required test file(s) missing from the release: #{missing.join(', ')}" } unless missing.empty?

                  selector
                end
        return { "ok" => false, "summary" => "the release has no tests (test/unit/test_*.rb); missing tests fail validation" } if files.empty?

        scratch = scratch_root
        cand = File.join(scratch, "release")
        FileUtils.mkdir_p(scratch, mode: 0o700)
        FileUtils.cp_r(staged_dir, cand)
        FileUtils.mkdir_p(File.join(scratch, "tmp"))
        argv = [RbConfig.ruby, "-I#{File.join(cand, 'lib')}", "-I#{File.join(cand, 'test')}", "-e",
                "ARGV.each { |f| require File.expand_path(f) }", *files]
        r = Sandbox.run(argv, chdir: cand, timeout: timeout, jail: { scratch => :write }, cancel: cancel,
                              env: { "HOME" => scratch, "TMPDIR" => File.join(scratch, "tmp") })
        out = r.output
        m = out.scan(SUMMARY).last
        if r.timed_out
          return { "ok" => false, "summary" => "tests timed out after #{timeout}s (killed with their process group)", "output" => out[-4000..] || out }
        end
        return { "ok" => false, "summary" => "tests cancelled" } if r.cancelled
        unless m
          return { "ok" => false, "summary" => "no test results reported (exit #{r.status&.exitstatus})", "output" => out[-4000..] || out }
        end

        runs, _a, failures, errors, skips = m.map(&:to_i)
        ok = r.status&.success? && failures.zero? && errors.zero? && runs.positive?
        { "ok" => ok, "runs" => runs, "failures" => failures, "errors" => errors, "skips" => skips,
          "jailed" => r.jailed, "files" => files.size, "exit_status" => r.status&.exitstatus,
          "summary" => "#{runs} runs, #{failures} failures, #{errors} errors, #{skips} skips (#{files.size} file(s)#{r.jailed ? ', sandboxed' : ''})",
          "output" => out[-4000..] || out }
      ensure
        Manifest.remove_tree!(scratch) if scratch && File.directory?(scratch)
      end
    end
  end
end
