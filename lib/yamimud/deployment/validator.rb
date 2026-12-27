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
      # snapshot: a consistent snapshot of the production data taken by the
      # server's writer (System); the candidate gets a verified copy of it.
      # fingerprint: the production facts this validation is valid for
      # (schema, configuration, pins, packs); a change invalidates it.
      def validate(staged_dir:, release_meta: {}, run_tests: nil, test_runner: nil, skip_reason: nil, cancel: nil, progress: nil,
                   snapshot: nil, fingerprint: nil)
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

        iso = isolation
        iso_detail = "#{iso['level']} (policy #{iso['policy']}; Landlock ABI #{iso.dig('capabilities', 'landlock_abi')})" \
                     "#{iso['limitations'].empty? ? '' : ": #{iso['limitations'].join('; ')}"}"
        if iso["ok"]
          add.("candidate_isolation", true, iso_detail, severity: iso["level"] == "isolated" ? :error : :warn)
          add.("isolation_limitations", false, iso_detail, severity: :warn) unless iso["level"] == "isolated"
        else
          add.("candidate_isolation", false, "required isolation unavailable, candidate code not run: #{iso_detail}")
        end

        tests = nil
        snap = nil
        extra = {}
        if errors.empty?
          snap = candidate_checks(staged_dir, add, cancel: cancel, progress: progress, snapshot: snapshot, extra: extra)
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
          "isolation" => iso.except("capabilities").merge("capabilities" => iso["capabilities"]),
          "snapshot" => snap,
          "expansion" => extra["expansion"],
          "production" => fingerprint,
          "validated_at" => Time.now.utc.iso8601
        }
      end

      # The effective candidate isolation under the configured policy.
      def isolation
        Sandbox.isolation(@config["deployment.validation.isolation"] || "automatic",
                          deny_network: @config["deployment.validation.network"].to_s != "allow")
      end

      def limits = Sandbox::DEFAULT_LIMITS.merge((@config["deployment.validation.limits"] || {}).to_h)

      # The production facts a validation holds for: schema, configuration,
      # pins and configured packs. Cheap (one small file hash each).
      def self.fingerprint(config, layout)
        sha = ->(p) { p && File.file?(p) ? Digest::SHA256.file(p).hexdigest : nil }
        { "data_schema" => Activator.new(config, layout).data_schema,
          "config_sha256" => sha.(config.path && File.expand_path(config.path)),
          "pins_sha256" => sha.(Content::Pinning.lock_path(config)),
          "content_packs" => Array(config["game.content_packs"]).map(&:to_s),
          "content_files" => content_stat(config),
          "content_pinning" => config["game.content_pinning"].to_s,
          # (1.0.10) the world's expansion ledger: an expansion applied
          # after validation invalidates it
          "expansions_sha256" => sha.(config.path_for("storage.data_dir") && File.join(config.path_for("storage.data_dir"), World::SeedExpansion::APPLIED_FILE)) }
      end

      # The configured packs' files, cheaply (names, sizes, mtimes; no
      # hashing): an edit to a pack after validation invalidates it.
      def self.content_stat(config)
        dir = config.path_for("game.content_dir")
        lines = Array(config["game.content_packs"]).map(&:to_s).sort.flat_map do |n|
          base = File.join(dir.to_s, n)
          Dir.glob("**/*", File::FNM_DOTMATCH, base: base).sort.filter_map do |f|
            st = File.lstat(File.join(base, f))
            "#{n}/#{f}:#{st.size}:#{st.mtime.to_i}" if st.file?
          rescue SystemCallError
            nil
          end
        end
        Digest::SHA256.hexdigest(lines.join("\n"))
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

      def candidate_checks(staged_dir, add, cancel:, progress:, snapshot: nil, extra: {})
        iso = isolation
        return nil unless iso["ok"]

        scratch = scratch_root
        cand = File.join(scratch, "release")
        FileUtils.mkdir_p(scratch, mode: 0o700)
        FileUtils.cp_r(staged_dir, cand)
        data = File.join(scratch, "data")
        progress&.call("copying the production data snapshot for the candidate")
        snap = data_copy(data, snapshot, cancel: cancel)
        add.("data_snapshot", snap["ok"], snap["ok"] ? "#{snap['source']}: #{snap['files']} file(s), #{snap['bytes']} bytes verified (#{snap['digest'].to_s[0, 12]})" :
                                                     "the data copy is not consistent: #{Array(snap['problems']).join('; ')}")
        return snap unless snap["ok"]

        cfg = File.join(scratch, "config.yml")
        File.write(cfg, YAML.dump(isolated_config(scratch, cand)))
        pins = candidate_pins(scratch, data)
        add.("content_pins", true, pins) if pins
        timeout = (@config["deployment.validation.timeout"] || 180).to_i
        jail = { scratch => :write }
        run = lambda do |*args|
          Sandbox.run([RbConfig.ruby, File.join(cand, "bin", "yamimud"), "--config", cfg, "--root", scratch, *args],
                      chdir: scratch, timeout: timeout, jail: jail, isolation: iso, limits: limits, cancel: cancel,
                      env: { "HOME" => scratch, "TMPDIR" => File.join(scratch, "tmp") })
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
        progress&.call("world expansions")
        extra["expansion"] = expansion_check(scratch, cfg, run, add)
        return snap if extra["expansion"] && !extra["expansion"]["ok"]

        progress&.call("candidate boot")
        r = run.("--boot-check")
        add.("candidate_boot", r.ok?, r.ok? ? "the candidate booted on the data copy: #{r.stdout.lines.last.to_s.strip}" : "the candidate failed to boot: #{tail(r)}")
        snap
      ensure
        Manifest.remove_tree!(scratch) if scratch && File.directory?(scratch) && !@config["deployment.validation.keep_scratch"]
      end

      # (1.0.10) World expansions the candidate's packs bring that the
      # production world hasn't applied: previewed (read-only, by this
      # engine: the manifests and seeds are only read) against the isolated
      # copy of the production data, then applied to that copy by the
      # candidate's own code, so the candidate's boot below runs on the
      # expanded world. Production applies them only in maintenance, with
      # explicit approval (update apply --approve-expansion). Conflicts,
      # an invalid result or a failed apply fail validation: they are
      # resolved in production first (or applied offline by an
      # administrator, --expand-seeds --apply --skip-conflicts).
      def expansion_check(scratch, cfg, run, add)
        conf = Config.load(cfg, root: scratch)
        runner = World::ExpansionRunner.new(conf)
        r = runner.preview
        s = r.summary.merge("code" => r.code, "report" => r.text[0, 6000])
        pending = Array(s["pending"])
        return nil if pending.empty? && r.ok?

        unless r.ok?
          why = Array(s["conflicts"]).first(3) + Array(s["problems"]).first(3) + Array(s["requirements"]).first(2)
          add.("world_expansion", false, "the pending world expansion#{pending.size == 1 ? '' : 's'} #{pending.join(', ')} can't be applied as it is: " \
                                         "#{why.join('; ')}#{s['dependents'].to_i.positive? ? " (#{s['dependents']} dependent additions with them)" : ''}. " \
                                         "Resolve the conflicts in production (or apply offline with --skip-conflicts), then validate again")
          return s.merge("ok" => false)
        end
        a = run.("--expand-seeds", "--apply")
        unless a.ok?
          add.("world_expansion", false, "the candidate could not apply the world expansion to the data copy: #{tail(a)}")
          return s.merge("ok" => false)
        end
        counts = Hash(s["added"]).sort.map { |k, v| "#{v} #{k}" }.join(", ")
        add.("world_expansion", true, "pending #{pending.join(', ')}: adds #{counts}; #{s['depending_additions']} additions depend on others; " \
                                      "applied to the data copy (the candidate boots on the expanded world). Production needs maintenance: " \
                                      "update apply --approve-expansion")
        s.merge("ok" => true)
      end

      def tail(r)
        return "timed out" if r.timed_out
        return "cancelled" if r.cancelled
        return "processes it started kept running after it exited (killed)" if r.leftovers

        r.output.lines.reject { |l| l.strip.empty? }.last(4).join(" | ").strip[0, 600]
      end

      # The candidate's data: a verified copy of the server's consistent
      # snapshot. Without one (a tool run with no server), the data is
      # copied directly only when no server holds it (nothing can change it
      # meanwhile); a running server's live files are never copied.
      def data_copy(dest, snapshot, cancel: nil)
        if snapshot
          rec = Snapshot.materialize!(snapshot, dest, cancel: cancel)
          return rec.merge("source" => "snapshot taken #{rec['taken_at']}")
        end
        src = @config.path_for("storage.data_dir")
        FileUtils.mkdir_p(dest, mode: 0o700)
        return { "ok" => true, "files" => 0, "bytes" => 0, "digest" => nil, "source" => "no production data yet" } unless File.directory?(src)

        lock = File.join(src, Engine::LOCK)
        if File.exist?(lock)
          held = File.open(lock, File::RDONLY) do |f|
            got = f.flock(File::LOCK_SH | File::LOCK_NB)
            f.flock(File::LOCK_UN) if got
            !got
          end
          if held
            return { "ok" => false, "source" => "live data",
                     "problems" => ["the server is running: its data can only be copied through a snapshot (validate from the server)"] }
          end
        end
        tmp = "#{dest}.snapshot"
        Snapshot.capture!(nil, src, tmp)
        rec = Snapshot.materialize!(tmp, dest, cancel: cancel)
        rec.merge("source" => "stopped server's data directory")
      ensure
        Snapshot.remove!(tmp) if tmp
      end

      # Production pins are kept in force for the candidate (never switched
      # off): when the server enforces pinning, the candidate's data copy
      # gets a content.lock with the digests the deployment would approve,
      # and the candidate must load under it.
      def candidate_pins(scratch, data)
        mode = @config["game.content_pinning"].to_s
        lock = Content::Pinning.read_lock(@config)
        return nil unless mode == "required" || (mode != "off" && lock)

        content = File.join(scratch, "content")
        packs = Array(@config["game.content_packs"]).map(&:to_s).select { |n| File.directory?(File.join(content, n)) }
        doc = { "version" => 1, "pinned_at" => Time.now.utc.iso8601,
                "packs" => packs.to_h { |n| sha, c = Content::Pinning.digest(File.join(content, n)); [n, { "sha256" => sha, "files" => c }] } }
        AtomicFile.write(File.join(data, Content::Pinning::LOCK), JSON.pretty_generate(doc), fsync: false)
        changed = packs.reject { |n| lock&.dig("packs", n, "sha256") == doc.dig("packs", n, "sha256") }
        "pinning #{mode} kept for the candidate; #{packs.size} pack(s) pinned#{changed.empty? ? ', none changed' : "; new digests for #{changed.join(', ')} (need approval at apply)"}"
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
          # pinning stays as in production (candidate_pins writes the lock)
          "game" => { "content_dir" => content }
        }
        ConfigHelpers.strip_secrets(Config.deep_merge(base, over))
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

      TEST_LIST = "test/deployment_tests.txt"

      def run_staged_tests(staged_dir, cancel: nil)
        timeout = (@config["deployment.test_timeout"] || 120).to_i.clamp(5, 3600)
        selector = Array(@config["deployment.test_files"]).map(&:to_s).reject(&:empty?)
        # (1.0.27) none configured: the release's own short list. Its whole
        # unit suite takes far longer than any sensible time limit here; it
        # is run before a release is made (docs/TESTING.md).
        list = File.join(staged_dir, TEST_LIST)
        if selector.empty? && File.file?(list)
          selector = File.readlines(list, encoding: "utf-8").map { |l| l.sub(/#.*/, "").strip }.reject(&:empty?)
          return { "ok" => false, "summary" => "#{TEST_LIST} names no tests; missing tests fail validation" } if selector.empty?
        end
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
        r = Sandbox.run(argv, chdir: cand, timeout: timeout, jail: { scratch => :write }, isolation: isolation, limits: limits,
                              cancel: cancel, env: { "HOME" => scratch, "TMPDIR" => File.join(scratch, "tmp") })
        out = r.output
        m = out.scan(SUMMARY).last
        if r.timed_out
          return { "ok" => false, "summary" => "tests timed out after #{timeout}s (killed with their process group); deployment.test_timeout is the limit", "output" => out[-4000..] || out }
        end
        return { "ok" => false, "summary" => "tests cancelled" } if r.cancelled
        if r.leftovers
          return { "ok" => false, "summary" => "processes started by the tests were still running after they finished (killed): not a pass",
                   "output" => out[-4000..] || out }
        end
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
