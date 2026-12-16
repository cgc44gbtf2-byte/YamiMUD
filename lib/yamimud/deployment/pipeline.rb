# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The expensive, engine-free part of a deployment: asking GitHub,
    # downloading and extracting, hashing, validating. It runs in a
    # background worker process (Operations) so the game loop never waits
    # on it, and touches only deployment/engine/staging/. Its results are
    # files the server reads: <id>.meta.json (what was staged, with the
    # tree's digest) and <id>.validation.json (what validation found, for
    # that digest).
    class Pipeline
      attr_reader :config, :layout, :client, :validator

      def initialize(config, layout: Layout.new(config), client: nil, progress: nil, cancel: nil, test_runner: nil)
        @config = config
        @layout = layout
        @client = client || GitHubClient.new(config, layout: layout)
        @validator = Validator.new(config, layout)
        @activator = Activator.new(config, layout)
        @progress = progress
        @cancel = cancel
        @test_runner = test_runner
      end

      def progress(msg) = @progress&.call(msg)

      def check(ref: nil, current_commit: nil)
        info = @client.latest_update(ref: ref)
        info.merge("checked_at" => Time.now.utc.iso8601, "current_version" => YamiMUD::VERSION,
                   "current_commit" => current_commit,
                   "update_available" => update_available?(info, current_commit))
      end

      # Release notes and the commits between what runs and ref.
      def changes(ref: nil, current_commit: nil)
        info = ref.to_s.empty? ? @client.latest_update : @client.resolve_ref(ref)
        out = info.slice("name", "version", "commit", "published_at").merge("notes" => info["notes"].to_s)
        if current_commit && info["commit"] && current_commit != info["commit"]
          begin
            out.merge!(@client.compare(current_commit, info["commit"]).slice("commits", "files", "ahead_by"))
          rescue Error => e
            out["compare_error"] = ConfigHelpers.redact_text(e.message)
          end
        end
        out
      end

      def update_available?(info, current_commit)
        if info["version"] && !info["version"].to_s.empty?
          begin
            return Gem::Version.new(info["version"].to_s) > Gem::Version.new(YamiMUD::VERSION)
          rescue ArgumentError
            nil
          end
        end
        return info["commit"] != current_commit if current_commit && info["commit"]

        !info["commit"].to_s.empty?
      end

      # Downloads (or copies a local source) into staging and records what
      # was staged. tls: {"front", "enabled"} for the classification.
      def fetch(ref: nil, by: "system", expected_sha256: nil, local_source: nil, tls: {})
        @layout.ensure_engine_directories!
        info = local_source ? local_meta(local_source, ref) : @client.latest_update(ref: ref)
        id = @layout.sanitize_release_id(info["tag"] || "#{info['version'] || 'commit'}-#{info['commit'].to_s[0, 8]}")
        if (reg = @activator.registry(id)) && info["commit"] && reg["commit"] && reg["commit"] != info["commit"]
          raise ValidationError, "release id #{id} already names commit #{reg['commit'][0, 12]}; #{info['commit'][0, 12]} must be staged under another id"
        end

        staged = @layout.staged_path(id)
        Manifest.remove_tree!(staged) if File.directory?(staged)
        FileUtils.rm_f([meta_path(id), validation_path(id)])
        art = if local_source
                progress("copying #{File.basename(local_source)}")
                stage_local(local_source, staged)
              else
                tar = File.join(@layout.staging_dir, ".#{id}.tar.gz")
                progress("downloading #{info['name']} (#{info['commit'].to_s[0, 12]})")
                dl = @client.download_archive(url: info.fetch("tarball_url"), dest_path: tar, expected_sha256: expected_sha256)
                check_cancel!
                progress("extracting (#{dl['bytes']} bytes)")
                begin
                  ex = @client.extract_tarball!(tar, staged, expect_commit: info["source"] == "local" ? nil : info["commit"])
                ensure
                  FileUtils.rm_f(tar)
                end
                dl.merge("files" => ex["files"])
              end
        check_cancel!
        progress("hashing the staged tree")
        manifest = Manifest.compute(staged)
        existing = @layout.release_path(id)
        if File.directory?(existing) && Manifest.digest(existing) != manifest["digest"]
          Manifest.remove_tree!(staged)
          raise ValidationError, "release #{id} already exists with different content; refusing to stage a different tree under the same id"
        end

        base = @layout.current_release_path || YamiMUD::ROOT
        diff = Classifier.diff_directories(base, staged)
        facts = Activator.release_facts(staged)
        classification = Classifier.classify(
          files: diff["all"], current_version: YamiMUD::VERSION, target_version: facts["version"] || info["version"],
          current_schema: @validator.current_data_schema, target_schema: facts["schema"],
          tls_front_active: tls.fetch("front", true), tls_enabled: tls.fetch("enabled", @config["tls.enabled"] == true)
        )
        classification["pack_changes"] = Classifier.pack_changes(@config.path_for("game.content_dir"), staged, Array(@config["game.content_packs"]))
        # (the packs that change are what the server loads now against the release's)
        classification["affected_packs"] = (classification["pack_changes"]["changed"] + classification["pack_changes"]["added"]).sort
        classification["live_reload_eligible"] &&= classification["pack_changes"]["configured_removed"].empty?
        ci = ci_status(info)
        meta = info.merge(
          "ci" => ci,
          "release_id" => id, "staged_dir" => staged, "version" => facts["version"] || info["version"],
          "schema" => facts["schema"], "copyover_format" => facts["copyover_format"],
          "artifact_sha256" => art["sha256"], "expected_sha256" => expected_sha256, "files_extracted" => art["files"],
          "digest" => manifest["digest"], "manifest" => manifest, "classification" => classification, "diff" => diff,
          "fetched_at" => Time.now.utc.iso8601, "fetched_by" => by
        )
        AtomicFile.write(meta_path(id), JSON.generate(meta), fsync: true)
        meta
      end

      def validate(release_id:, by: "system", run_tests: nil, skip_reason: nil, snapshot: nil, fingerprint: nil)
        meta = staged_meta!(release_id)
        progress("validating #{meta['release_id']}")
        fingerprint ||= Validator.fingerprint(@config, @layout)
        res = @validator.validate(staged_dir: meta["staged_dir"], release_meta: meta, run_tests: run_tests,
                                  test_runner: @test_runner, skip_reason: skip_reason, cancel: @cancel,
                                  progress: ->(m) { progress(m) }, snapshot: snapshot, fingerprint: fingerprint)
        changed = Array(meta.dig("classification", "pack_changes", "changed")) & Array(@config["game.content_packs"]).map(&:to_s)
        res["pack_digests"] = changed.to_h { |n| [n, Content::Pinning.digest(File.join(meta["staged_dir"], "content", n))] }
        res = res.merge("release_id" => meta["release_id"], "validated_by" => by)
        res["ok"] = false if res["digest"] != meta["digest"]
        res["errors"] << "artifact_integrity: the staged tree changed after it was fetched" if res["digest"] != meta["digest"]
        AtomicFile.write(validation_path(meta["release_id"]), JSON.generate(res), fsync: true)
        res
      end

      # The commit's CI state (GitHub Actions and other checks), recorded
      # with the staged release: automatic deployments need it to have
      # passed (deployment.ci). Unavailable is recorded as not passed.
      def ci_status(info)
        return nil if @config["deployment.ci.check"] == false || info["source"] == "local" || info["commit"].to_s.empty?

        progress("checking CI for #{info['commit'].to_s[0, 12]}")
        @client.ci_status(info["commit"], required: Array(@config["deployment.ci.required_checks"]))
               .merge("commit" => info["commit"], "checked_at" => Time.now.utc.iso8601)
      rescue Error => e
        { "ok" => false, "detail" => "CI status unavailable: #{ConfigHelpers.redact_text(e.message)[0, 200]}", "commit" => info["commit"] }
      end

      def meta_path(id) = File.join(@layout.staging_dir, "#{id}.meta.json")
      def validation_path(id) = File.join(@layout.staging_dir, "#{id}.validation.json")

      def staged_meta(id)
        return nil unless @layout.valid_release_id?(id.to_s)

        p = meta_path(id)
        File.file?(p) ? JSON.parse(File.read(p)) : nil
      rescue JSON::ParserError
        nil
      end

      def staged_meta!(id)
        id ||= @layout.list_staged.first
        raise ValidationError, "no staged release found (run 'update fetch' first)" unless id

        meta = staged_meta(id)
        raise ValidationError, "staged release #{id} has no fetch record; fetch it again" unless meta && File.directory?(@layout.staged_path(id))

        meta
      end

      def validation_for(id)
        return nil unless @layout.valid_release_id?(id.to_s)

        p = validation_path(id)
        File.file?(p) ? JSON.parse(File.read(p)) : nil
      rescue JSON::ParserError
        nil
      end

      private

      def check_cancel!
        raise Error, "cancelled" if @cancel&.call
      end

      def local_meta(src, ref)
        name = ref || File.basename(src.to_s).sub(/\.(tar\.gz|tgz)\z/, "")
        { "source" => "local", "channel" => @config["deployment.channel"] || "stable", "ref" => name, "tag" => name,
          "version" => nil, "commit" => nil, "name" => name, "notes" => "Staged from a local archive or directory" }
      end

      def stage_local(src, staged)
        if File.file?(src) && src.end_with?(".tar.gz", ".tgz")
          sha = Digest::SHA256.file(src).hexdigest
          ex = @client.extract_tarball!(src, staged)
          { "sha256" => sha, "files" => ex["files"] }
        elsif File.directory?(src)
          FileUtils.mkdir_p(File.dirname(staged))
          FileUtils.cp_r(src, staged)
          Manifest.walk(File.realpath(staged), "") do |_rel, full, st|
            raise ValidationError, "local source contains a symlink" if st.symlink?

            File.chmod(st.directory? ? 0o755 : ((st.mode & 0o111).positive? ? 0o755 : 0o644), full)
          end
          launcher = File.join(staged, "bin", "yamimud")
          File.chmod(0o755, launcher) if File.file?(launcher)
          { "sha256" => nil, "files" => Manifest.compute(staged)["files"] }
        else
          raise ValidationError, "local source not found: #{src}"
        end
      end
    end
  end
end
