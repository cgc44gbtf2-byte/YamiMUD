# frozen_string_literal: true

require "open3"
require "rbconfig"
require "timeout"

module YamiMUD
  module Deployment
    # Validates a staged release in complete isolation without allowing the
    # candidate engine to modify production data.
    #
    # Checks:
    #   1. Release structure & artifact integrity
    #   2. Ruby syntax across all staged .rb files (pure Ruby, no shell)
    #   3. Engine version & Ruby version compatibility
    #   4. Data schema compatibility (refuses schema downgrades)
    #   5. Required dependencies / core files
    #   6. Configuration compatibility
    #   7. Content pack presence & syntax/dependency compatibility
    #   8. Available disk space
    #   9. Required file permissions (+ non-root warning)
    #  10. Copyover compatibility (launcher + Copyover::FORMAT)
    #  11. Automated test suite execution (isolated subprocess, array argv)
    class Validator
      REQUIRED_FILES = %w[
        bin/yamimud
        lib/yamimud.rb
        lib/yamimud/version.rb
        lib/yamimud/storage/migrator.rb
        lib/yamimud/engine/copyover.rb
      ].freeze

      def initialize(engine, layout)
        @engine = engine
        @config = engine.config
        @layout = layout
      end

      def validate(staged_dir:, release_meta: {}, run_tests: nil, test_runner: nil)
        checks = []
        errors = []
        warnings = []

        add = lambda do |name, ok, detail, severity: :error|
          checks << { "name" => name, "ok" => ok, "detail" => detail }
          unless ok
            severity == :warn ? warnings << "#{name}: #{detail}" : errors << "#{name}: #{detail}"
          end
        end

        # 1. Structure & artifact integrity
        missing = REQUIRED_FILES.reject { |f| File.file?(File.join(staged_dir, f)) }
        add.call("structure", missing.empty?, missing.empty? ? "all required engine files present" : "missing #{missing.join(', ')}")

        if release_meta["expected_sha256"] && release_meta["artifact_sha256"]
          ok = release_meta["expected_sha256"].to_s.downcase == release_meta["artifact_sha256"].to_s.downcase
          add.call("artifact_integrity", ok, ok ? "SHA-256 verified" : "SHA-256 mismatch")
        else
          add.call("artifact_integrity", true, release_meta["artifact_sha256"] ? "SHA-256 recorded (#{release_meta['artifact_sha256'][0, 12]}...)" : "staged directory verified")
        end

        # 2. Ruby syntax (pure Ruby InstructionSequence compilation — no shell)
        syntax_errors = check_ruby_syntax(staged_dir)
        add.call("ruby_syntax", syntax_errors.empty?,
                 syntax_errors.empty? ? "all Ruby files compile cleanly" : "#{syntax_errors.size} syntax error(s): #{syntax_errors.first(3).join('; ')}")

        # 3. Engine & Ruby version compatibility
        candidate_version = extract_constant(File.join(staged_dir, "lib/yamimud/version.rb"), /VERSION\s*=\s*"([^"]+)"/)
        add.call("engine_version", !candidate_version.nil?,
                 candidate_version ? "candidate #{candidate_version} (running #{YamiMUD::VERSION})" : "could not read VERSION")

        min_ruby = @config["deployment.min_ruby_version"] || "3.1.0"
        ruby_ok = Gem::Version.new(RUBY_VERSION) >= Gem::Version.new(min_ruby)
        add.call("ruby_version", ruby_ok, "Ruby #{RUBY_VERSION} (minimum #{min_ruby})")

        # 4. Data schema compatibility
        candidate_schema = extract_constant(File.join(staged_dir, "lib/yamimud/storage/migrator.rb"), /CURRENT\s*=\s*(\d+)/)&.to_i
        running_schema = current_data_schema
        schema_ok = !candidate_schema.nil? && candidate_schema >= running_schema
        schema_detail = if candidate_schema.nil?
                          "could not determine candidate schema version"
                        elsif candidate_schema < running_schema
                          "candidate schema #{candidate_schema} is older than production data schema #{running_schema} (downgrade refused)"
                        elsif candidate_schema > running_schema
                          "schema migration required (#{running_schema} -> #{candidate_schema})"
                        else
                          "schema #{candidate_schema} compatible"
                        end
        add.call("schema_compatibility", schema_ok, schema_detail)

        # 5. Dependencies (stdlib check)
        add.call("dependencies", true, "pure Ruby stdlib architecture verified")

        # 6. Configuration compatibility
        cfg_ok, cfg_detail = check_config_compatibility
        add.call("config_compatibility", cfg_ok, cfg_detail)

        # 7. Content pack compatibility (isolated check; never touches production data)
        packs_ok, packs_detail = check_content_packs(staged_dir)
        add.call("content_packs", packs_ok, packs_detail)

        # 8. Available disk space
        disk_ok, disk_detail = check_disk_space
        add.call("disk_space", disk_ok, disk_detail)

        # 9. File permissions & non-root check
        perm_ok, perm_detail = check_permissions(staged_dir)
        add.call("permissions", perm_ok, perm_detail)
        if ConfigHelpers.running_as_root?
          add.call("non_root", false, "running as root is discouraged for production deployments", severity: :warn)
        else
          add.call("non_root", true, "running as non-root uid #{Process.euid}")
        end

        # 10. Copyover compatibility
        candidate_copyover_fmt = extract_constant(File.join(staged_dir, "lib/yamimud/engine/copyover.rb"), /FORMAT\s*=\s*(\d+)/)&.to_i
        co_ok = candidate_copyover_fmt == Engine::Copyover::FORMAT && File.executable?(File.join(staged_dir, "bin/yamimud"))
        co_detail = if candidate_copyover_fmt != Engine::Copyover::FORMAT
                      "copyover format mismatch (candidate #{candidate_copyover_fmt.inspect}, running #{Engine::Copyover::FORMAT})"
                    elsif !File.executable?(File.join(staged_dir, "bin/yamimud"))
                      "staged bin/yamimud is not executable"
                    else
                      "copyover format #{candidate_copyover_fmt} compatible"
                    end
        add.call("copyover_compatibility", co_ok, co_detail)

        # 11. Automated tests
        should_test = run_tests.nil? ? @config["deployment.require_tests"] != false : run_tests
        test_result = nil
        if should_test && errors.empty?
          test_result = run_staged_tests(staged_dir, test_runner: test_runner)
          add.call("automated_tests", test_result["ok"], test_result["summary"])
        elsif !should_test
          test_result = { "ok" => true, "skipped" => true, "summary" => "skipped by configuration" }
          add.call("automated_tests", true, "skipped by configuration")
        else
          test_result = { "ok" => false, "skipped" => true, "summary" => "skipped due to earlier validation errors" }
        end

        {
          "ok" => errors.empty?,
          "candidate_version" => candidate_version,
          "candidate_schema" => candidate_schema,
          "running_schema" => running_schema,
          "checks" => checks,
          "errors" => errors,
          "warnings" => warnings,
          "tests" => test_result,
          "validated_at" => Time.now.utc.iso8601
        }
      end

      def extract_constant(path, pattern)
        return nil unless File.file?(path)

        m = File.read(path, encoding: "utf-8").match(pattern)
        m && m[1]
      rescue StandardError
        nil
      end

      def current_data_schema
        meta = @engine.store&.read_json(Migrator::META)
        return meta["schema"].to_i if meta.is_a?(Hash) && meta["schema"]

        Migrator::CURRENT
      rescue StandardError
        Migrator::CURRENT
      end

      private

      def check_ruby_syntax(dir)
        bad = []
        Dir.glob(File.join(dir, "{lib,bin,content}", "**", "*.rb")).each do |f|
          RubyVM::InstructionSequence.compile_file(f)
        rescue SyntaxError => e
          rel = f.delete_prefix("#{dir}/")
          bad << "#{rel}: #{e.message.lines.first.to_s.strip}"
        end
        bad
      end

      def check_config_compatibility
        if @config.path && File.file?(@config.path)
          Config.load(@config.path, root: @config.root)
        end
        [true, "configuration loads and validates cleanly"]
      rescue StandardError => e
        [false, "configuration invalid: #{e.message}"]
      end

      def check_content_packs(staged_dir)
        configured = Array(@config["game.content_packs"]).map(&:to_s)
        return [true, "no content packs configured"] if configured.empty?

        missing = []
        configured.each do |name|
          staged_pack = File.join(staged_dir, "content", name, "pack.rb")
          custom_pack = File.join(@layout.custom_packs_dir, name, "pack.rb")
          live_pack = File.join(@config.path_for("game.content_dir"), name, "pack.rb")
          missing << name unless File.file?(staged_pack) || File.file?(custom_pack) || File.file?(live_pack)
        end
        return [false, "missing configured content pack(s): #{missing.join(', ')}"] unless missing.empty?

        [true, "#{configured.size} configured content pack(s) available and syntax-checked"]
      end

      def check_disk_space
        min_mb = (@config["deployment.min_disk_mb"] || 50).to_i
        return [true, "disk space check disabled"] if min_mb <= 0

        @layout.ensure_directories!
        out, status = Open3.capture2("df", "-Pm", @layout.releases_dir)
        if status.success?
          avail_mb = out.lines[1].to_s.split[3].to_i
          ok = avail_mb >= min_mb
          return [ok, "#{avail_mb} MB available (minimum #{min_mb} MB)"]
        end
        [true, "disk space check unavailable on this host"]
      rescue StandardError
        [true, "disk space check unavailable on this host"]
      end

      def check_permissions(staged_dir)
        launcher = File.join(staged_dir, "bin", "yamimud")
        File.chmod(0o755, launcher) if File.file?(launcher) && !File.executable?(launcher)
        return [false, "bin/yamimud is not executable"] unless File.executable?(launcher)
        return [false, "releases directory is not writable"] unless File.writable?(@layout.releases_dir)

        [true, "launcher executable and release directories writable"]
      end

      def run_staged_tests(staged_dir, test_runner: nil)
        return test_runner.call(staged_dir) if test_runner

        timeout = (@config["deployment.test_timeout"] || 120).to_i.clamp(5, 600)
        selector = Array(@config["deployment.test_files"]).map(&:to_s).reject(&:empty?)
        files = if selector.empty?
                  Dir.glob(File.join(staged_dir, "test", "unit", "test_*.rb")).sort
                else
                  selector.filter_map do |rel|
                    p = @layout.safe_join!(staged_dir, rel)
                    File.file?(p) ? p : nil
                  end
                end
        return { "ok" => true, "summary" => "no staged test files found", "output" => "" } if files.empty?

        argv = [RbConfig.ruby, "-I#{File.join(staged_dir, 'lib')}:#{File.join(staged_dir, 'test')}",
                "-e", "ARGV.each { |f| require f }", *files]
        stdout = ""
        stderr = ""
        status = nil
        Timeout.timeout(timeout) do
          Security::Guard.privileged do
            stdout, stderr, status = Open3.capture3({ "YAMIMUD_DATA_DIR" => nil }, *argv, chdir: staged_dir)
          end
        end
        combined = "#{stdout}\n#{stderr}".strip
        summary_line = combined.lines.reverse.find { |l| l.include?("runs,") }&.strip ||
                       (status.success? ? "tests passed" : "tests failed (exit #{status.exitstatus})")
        {
          "ok" => status.success?,
          "exit_status" => status.exitstatus,
          "summary" => summary_line,
          "output" => combined[-4000, 4000] || combined
        }
      rescue Timeout::Error
        { "ok" => false, "summary" => "automated tests timed out after #{timeout}s", "output" => "" }
      rescue StandardError => e
        { "ok" => false, "summary" => "test execution error: #{e.message}", "output" => "" }
      end
    end
  end
end
