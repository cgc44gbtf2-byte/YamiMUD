# frozen_string_literal: true

require "tmpdir"
require "open3"
require "rbconfig"
require "yaml"

module YamiMUD
  class World
    # (1.0.10) The administrator's and the deployment system's way to
    # preview, apply and verify world expansions (SeedExpansion) on a
    # configured universe. bin/yamimud --expand-seeds and the deployment
    # supervisor's maintenance both use it.
    #
    # preview  never changes anything: no recovery is replayed into the
    #          data, no migration runs, no universe record, journal
    #          directory, lock file, seeded list or ledger is written. When
    #          the data needs recovery (journalled transactions not yet
    #          applied) or a migration before an accurate preview is
    #          possible, the requirement is reported and the preview is
    #          computed on an isolated temporary copy where that was done.
    #          Fallback transactions whose owner can't be confirmed stop it.
    # apply    (the caller holds the maintenance and data locks and opened
    #          the store, recovered and migrated) plans; refuses an invalid
    #          plan, and conflicts unless skip_conflicts; boots a copy of the
    #          data with the plan applied and refuses if that copy doesn't
    #          boot cleanly; makes a backup and verifies it (fsck equal to
    #          the data's own, every file identical); then applies in one
    #          transaction.
    # verify   after apply (deployment maintenance, before players return):
    #          nothing pending, the world valid, and a clean boot of a copy.
    class ExpansionRunner
      Result = Struct.new(:code, :lines, :plan, :summary, keyword_init: true) do
        def ok? = code.zero?
        def text = lines.join("\n")
      end

      attr_reader :config

      def initialize(config, packs: nil, launcher: File.join(YamiMUD::ROOT, "bin", "yamimud"))
        @config = config
        @names = packs || Array(config["game.content_packs"])
        @launcher = launcher
      end

      def data_dir = @config.path_for("storage.data_dir")

      # {name => dir} of the named packs that have expansions.
      def packs
        base = File.realpath(@config.path_for("game.content_dir"))
        @names.to_h do |n|
          raise ValidationError, "invalid pack name #{n}" unless Content::Loader::NAME_PATTERN.match?(n.to_s)

          [n.to_s, File.join(base, n.to_s)]
        end.select { |_, d| File.directory?(d) && !SeedExpansion.manifests(d).empty? }
      end

      # -- preview -------------------------------------------------------------------------

      def preview
        lines = []
        dir = data_dir
        ps = packs
        return Result.new(code: 0, lines: ["No content pack named here has a world expansion."], summary: summary(nil, [])) if ps.empty?
        unless File.directory?(File.join(dir.to_s, "world"))
          return Result.new(code: 0, lines: ["There is no world here yet: a new world seeds every area, expansions included."], summary: summary(nil, []))
        end
        if File.exist?(BackupManager.journal_path(dir))
          return Result.new(code: 3, lines: ["Requirement: an interrupted restore of #{dir} must be finished first (it is, at the next start or offline tool). Nothing was changed."],
                            summary: summary(nil, ["interrupted restore"]))
        end
        lines << "Note: the server is running; this preview shows its last saved state." if MaintenanceLock.server_running?(dir)
        store = begin
          Store.new(dir, fsync: false, read_only: true, fallback_dir: @config.path_for("storage.fallback_dir"),
                         legacy_fallback_dirs: @config.paths_for("storage.legacy_fallback_dirs"))
        rescue StorageError => e
          return Result.new(code: 3, lines: ["Requirement: #{e.message}"], summary: summary(nil, [e.message]))
        end
        need = store.recovery_needed
        if need[:blocked]
          return Result.new(code: 3, lines: ["Requirement: #{need[:blocked]}", "No preview is possible until that is decided. Nothing was changed."],
                            summary: summary(nil, ["fallback ownership"]))
        end
        schema = Migrator.new(store).schema
        reqs = []
        reqs << "#{need[:primary]} journalled transaction(s) not yet applied to the data files" if need[:primary].positive?
        reqs << "#{need[:fallback]} transaction(s) in this universe's fallback journal" if need[:fallback].positive?
        reqs << "a data migration (schema #{schema} -> #{Migrator::CURRENT})" if schema < Migrator::CURRENT
        if schema > Migrator::CURRENT
          return Result.new(code: 3, lines: ["Requirement: the data is schema #{schema}, newer than this release (#{Migrator::CURRENT}). Nothing was changed."],
                            summary: summary(nil, ["newer schema"]))
        end
        plan = nil
        exp = nil
        if reqs.empty?
          exp = SeedExpansion.new(store: store, packs: ps)
          plan = exp.plan
        else
          lines << "Requirement before applying: #{reqs.join('; ')} (done at the next start, or by --expand-seeds --apply first)."
          lines << "This preview was computed on an isolated temporary copy where that was done; the data itself is unchanged."
          Dir.mktmpdir("yamimud-preview-") do |tmp|
            copy = File.join(tmp, "data")
            isolated_copy(dir, copy, store)
            cs = Store.new(copy, fsync: false)
            cs.recover!
            store.fallback_survey.select { |e| e[:status] == :own && e[:current] }.each do |e|
              e[:ops].each { |ops| cs.commit(ops.map { |o| o.slice("op", "path", "data") }) }
            end
            Migrator.new(cs).migrate!
            exp = SeedExpansion.new(store: cs, packs: ps)
            plan = exp.plan
          end
        end
        lines << exp.report(plan)
        lines << (plan.expansions.empty? ? "" : "\nPreview only: nothing was changed. Add --apply to back up, verify, validate and apply.")
        code = if !plan.valid? then 1
               elsif plan.conflict? then 1
               else 0
               end
        Result.new(code: code, lines: lines.reject(&:empty?), plan: plan, summary: summary(plan, reqs))
      end

      # A machine-readable summary (deployment validation records it).
      def summary(plan, requirements)
        return { "pending" => [], "requirements" => requirements } unless plan

        { "pending" => plan.expansions, "added" => plan.added.to_h, "already" => plan.already.to_h,
          "conflicts" => plan.items.select { |i| %w[skipped failed].include?(i.state) && !i.why.to_s.include?("depends on") }.map { |i| "#{i.expansion}: #{i.why}" },
          "dependents" => plan.items.count { |i| %w[skipped failed].include?(i.state) && i.why.to_s.include?("depends on") },
          "depending_additions" => plan.items.count { |i| i.state == "planned" && i.deps.any? { |d| d.start_with?("item:") } },
          "problems" => plan.problems, "areas" => plan.writes.keys.sort, "requirements" => requirements,
          "notes" => plan.notes }
      end

      # -- apply ---------------------------------------------------------------------------

      # store: the opened (recovered, migrated) production store; the caller
      # holds the locks. backups: a BackupManager.
      def apply(store, backups, skip_conflicts: false, boot_check: true)
        lines = []
        exp = SeedExpansion.new(store: store, packs: packs)
        plan = exp.plan
        lines << exp.report(plan)
        return Result.new(code: 0, lines: lines, plan: plan, summary: summary(plan, [])) if plan.expansions.empty?

        unless plan.valid?
          return Result.new(code: 1, lines: lines + ["Refusing: the expanded world would not be valid (above). Nothing was changed."], plan: plan,
                            summary: summary(plan, []))
        end
        if plan.conflict? && !skip_conflicts
          return Result.new(code: 1, lines: lines + ["Refusing: resolve the conflicts above (or re-run with --skip-conflicts to leave exactly " \
                                                     "those additions, and everything depending on them, out). Nothing was changed."],
                            plan: plan, summary: summary(plan, []))
        end
        if boot_check
          problems = boot_with_plan(store, plan, skip_conflicts)
          unless problems.empty?
            return Result.new(code: 1, lines: lines + ["Refusing: a copy of the data with the expansion applied did not boot cleanly: " \
                                                       "#{problems.first(5).join('; ')}. Nothing was changed."], plan: plan, summary: summary(plan, []))
          end
          lines << "A copy of the data with the expansion applied booted cleanly."
        end
        name, why = verified_backup(store, backups)
        return Result.new(code: 1, lines: lines + ["Refusing: #{why}. Nothing was changed."], plan: plan, summary: summary(plan, [])) unless name

        lines << "Backup #{name} made and verified."
        written = exp.apply!(plan, skip_conflicts: skip_conflicts)
        state = plan.expansions.map { |k| "#{k} #{plan.complete?(k) ? 'applied' : 'partially applied (see above)'}" }
        lines << "#{state.join('; ')}: #{written} area file(s) written in one transaction."
        lines << "If anything is wrong, stop the server and restore the backup: bin/yamimud --config <config> --restore #{name}"
        Result.new(code: 0, lines: lines, plan: plan, summary: summary(plan, []).merge("backup" => name))
      end

      # After apply (maintenance): nothing pending, valid, boots cleanly.
      def verify(store)
        exp = SeedExpansion.new(store: store, packs: packs)
        plan = exp.plan
        problems = []
        problems << "still pending: #{plan.expansions.join(', ')}" unless plan.expansions.empty?
        problems.concat(plan.problems)
        problems.concat(boot_copy(store)) if problems.empty?
        Result.new(code: problems.empty? ? 0 : 1,
                   lines: problems.empty? ? ["The expanded world is complete, valid and boots cleanly."] : problems.map { |p| "problem: #{p}" },
                   plan: plan, summary: summary(plan, []))
      end

      # -- helpers ------------------------------------------------------------------------

      # A backup of the store's data, verified: the backup's check finds
      # exactly what the data's own check finds, and every file is identical.
      # [name, nil] or [nil, why].
      def verified_backup(store, backups)
        live = Fsck.new(store).run.findings.map { |f| "#{f.severity} #{f.file} #{f.message}" }.sort
        backup = backups.snapshot!("pre-expansion")
        name = File.basename(backup)
        copied = backups.check(name).findings.map { |f| "#{f.severity} #{f.file} #{f.message}" }.sort
        files = data_files(store.root)
        mismatch = files.reject do |f|
          b = File.join(backup, f)
          File.file?(b) && OpenSSL::Digest::SHA256.file(File.join(store.root, f)).hexdigest == OpenSSL::Digest::SHA256.file(b).hexdigest
        end
        return [name, nil] if copied == live && mismatch.empty?

        why = mismatch.empty? ? "its check differs from the data's: #{(copied - live).first(3).join('; ')}" : "#{mismatch.size} file(s) differ: #{mismatch.first(5).join(', ')}"
        [nil, "the backup #{name} did not verify (#{why})"]
      end

      def data_files(root)
        Dir.glob("**/*", File::FNM_DOTMATCH, base: root).reject { |f| f.split("/").any? { |p| p.start_with?(".") } || f.end_with?(".lock") }
           .select { |f| File.file?(File.join(root, f)) }.sort
      end

      # Copies a data directory for isolated work: everything but locks,
      # and without the universe record (the copy must never pass for the
      # universe itself).
      def isolated_copy(src, dest, _store = nil)
        FileUtils.mkdir_p(dest, mode: 0o700)
        keep = [Content::Pinning::LOCK]
        Dir.glob("**/*", File::FNM_DOTMATCH, base: src).each do |f|
          next unless File.file?(File.join(src, f))
          next if f.split("/").any? { |p| p.start_with?(".") } || (f.end_with?(".lock") && !keep.include?(f))
          next if f == Store::FallbackJournal::UNIVERSE_FILE

          to = File.join(dest, f)
          FileUtils.mkdir_p(File.dirname(to))
          FileUtils.cp(File.join(src, f), to)
        end
        dest
      end

      # Boots a copy of the store's data with the plan applied; returns problems.
      def boot_with_plan(store, plan, skip_conflicts)
        Dir.mktmpdir("yamimud-expand-check-") do |tmp|
          copy = isolated_copy(store.root, File.join(tmp, "data"))
          cs = Store.new(copy, fsync: false)
          SeedExpansion.new(store: cs, packs: packs).tap { |e| e.apply!(e.plan, skip_conflicts: skip_conflicts) }
          _ = plan
          boot_dir(tmp, copy)
        end
      end

      def boot_copy(store)
        Dir.mktmpdir("yamimud-expand-verify-") do |tmp|
          boot_dir(tmp, isolated_copy(store.root, File.join(tmp, "data")))
        end
      end

      # Runs this release's --boot-check on `data` with every path and
      # listener moved into tmp. Returns problems ([] if it booted cleanly).
      def boot_dir(tmp, data)
        over = {
          "storage" => { "data_dir" => data, "backup_dir" => File.join(tmp, "backups"), "fallback_dir" => File.join(tmp, "fallback"),
                         "legacy_fallback_dirs" => [], "fsync" => false },
          "logging" => { "file" => File.join(tmp, "log", "server.log"), "audit_file" => File.join(tmp, "log", "audit.log"), "stdout" => false },
          "metrics" => { "file" => File.join(tmp, "log", "metrics.json"), "http" => { "enabled" => false } },
          "network" => { "host" => "127.0.0.1", "port" => 0 },
          "tls" => { "enabled" => false }, "websocket" => { "enabled" => false }, "studio" => { "enabled" => false },
          "deployment" => { "enabled" => false }, "security" => { "landlock" => "off", "hash_workers" => 0 },
          "game" => { "content_dir" => @config.path_for("game.content_dir") }
        }
        cfg = Deployment::ConfigHelpers.strip_secrets(Config.deep_merge(Marshal.load(Marshal.dump(@config.data)), over))
        path = File.join(tmp, "config.yml")
        File.write(path, YAML.dump(cfg))
        out, status = Open3.capture2e({ "HOME" => tmp }, RbConfig.ruby, @launcher, "--config", path, "--root", tmp, "--boot-check")
        return [] if status.success?

        report = out.lines.reverse.find { |l| l.start_with?("{") }
        doc = report ? (JSON.parse(report) rescue {}) : {}
        errors = File.exist?(File.join(tmp, "log", "server.log")) ? File.readlines(File.join(tmp, "log", "server.log")).grep(/ ERROR | FATAL /).map(&:strip) : []
        [doc["error"] || "boot check failed (#{doc.slice('errors_logged', 'missing_packs').inspect})", *errors.first(5)].compact
      end
    end
  end
end
