# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Manages the isolated release directory architecture:
    #
    #   <base_dir>/
    #     current -> releases/<release_id>
    #     releases/<release_id>/
    #     shared/
    #       config/ data/ backups/ logs/ custom_packs/ secrets/
    #     deployment/
    #       engine/        written by the game server (it may be sandboxed):
    #         staging/ ops/ requests/ health/ history/ logs/ inbox/
    #         snapshots/ content_tx/
    #         journal.json attempts.json deployment.lock heartbeat.json
    #         content_tx.json (a content transaction until it is committed)
    #         migration.json (a migration's engine-side states)
    #       supervisor/    written only by the deployment supervisor (or by
    #                      the server itself when it runs without one and
    #                      without the Landlock sandbox):
    #         responses/ releases/ last_known_good.json state.json
    #         pointer.json supervisor.json migration.json
    #
    # Production data, configuration, credentials, player saves, custom packs,
    # TLS certificates, and backups live under shared/ (or the configured
    # production paths) and are never overwritten when activating a release.
    # A sandboxed server can write only deployment/engine/: releases/, the
    # `current` link and the supervisor's records are out of its reach, and
    # activation is a request the supervisor carries out (Activator).
    class Layout
      RELEASE_ID_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,95}\z/

      attr_reader :base_dir, :releases_dir, :shared_dir, :deployment_dir, :current_link

      def initialize(config)
        @config = config
        @base_dir = File.expand_path(config["deployment.base_dir"] || ".", config.root)
        @releases_dir = resolve_dir(config["deployment.releases_dir"] || "releases")
        @shared_dir = resolve_dir(config["deployment.shared_dir"] || "shared")
        @deployment_dir = resolve_dir(config["deployment.state_dir"] || "deployment")
        @current_link = resolve_dir(config["deployment.current_link"] || "current")
      end

      def engine_dir = File.join(@deployment_dir, "engine")
      def supervisor_dir = File.join(@deployment_dir, "supervisor")
      def staging_dir = File.join(engine_dir, "staging")
      def history_dir = File.join(engine_dir, "history")
      def logs_dir = File.join(engine_dir, "logs")
      def ops_dir = File.join(engine_dir, "ops")
      def requests_dir = File.join(engine_dir, "requests")
      def health_dir = File.join(engine_dir, "health")
      def inbox_dir = File.join(engine_dir, "inbox")

      # further directories releases may be imported from
      # (deployment.local_sources, under the root when relative).
      def local_source_dirs = Array(@config["deployment.local_sources"]).map { |d| File.expand_path(d.to_s, @config.root) }.uniq
      def snapshots_dir = File.join(engine_dir, "snapshots")
      def content_tx_dir = File.join(engine_dir, "content_tx")
      def content_tx_path = File.join(engine_dir, "content_tx.json")
      def engine_migration_path = File.join(engine_dir, "migration.json")
      def supervisor_migration_path = File.join(supervisor_dir, "migration.json")
      def journal_path = File.join(engine_dir, "journal.json")
      def attempts_path = File.join(engine_dir, "attempts.json")
      def heartbeat_path = File.join(engine_dir, "heartbeat.json")
      def lock_path = File.join(engine_dir, "deployment.lock")
      def responses_dir = File.join(supervisor_dir, "responses")
      def registry_dir = File.join(supervisor_dir, "releases")
      def last_known_good_path = File.join(supervisor_dir, "last_known_good.json")
      def pointer_path = File.join(supervisor_dir, "pointer.json")
      def supervisor_state_path = File.join(supervisor_dir, "state.json")
      def supervisor_presence_path = File.join(supervisor_dir, "supervisor.json")

      ENGINE_DIRS = %i[engine_dir staging_dir history_dir logs_dir ops_dir requests_dir health_dir inbox_dir snapshots_dir
                       content_tx_dir].freeze
      SUPERVISOR_DIRS = %i[supervisor_dir responses_dir registry_dir].freeze

      def shared_config_dir = File.join(@shared_dir, "config")
      def shared_data_dir = File.join(@shared_dir, "data")
      def shared_backups_dir = File.join(@shared_dir, "backups")
      def shared_logs_dir = File.join(@shared_dir, "logs")
      def custom_packs_dir = File.join(@shared_dir, "custom_packs")
      def secrets_dir = File.join(@shared_dir, "secrets")

      # Every directory (before the sandbox, and in the supervisor).
      def ensure_directories!
        [
          @releases_dir, @shared_dir, @deployment_dir,
          shared_config_dir, shared_data_dir, shared_backups_dir,
          shared_logs_dir, custom_packs_dir
        ].each { |d| FileUtils.mkdir_p(d) }
        (ENGINE_DIRS + SUPERVISOR_DIRS).each { |m| FileUtils.mkdir_p(send(m), mode: 0o700) }
        FileUtils.mkdir_p(secrets_dir, mode: 0o700)
        File.chmod(0o700, secrets_dir) if @config["security.restrict_permissions"] && File.directory?(secrets_dir)
        migrate_legacy!
        true
      end

      # Only what the server itself may write (it may be sandboxed: never
      # touches releases/, current or the supervisor's records).
      def ensure_engine_directories!
        ENGINE_DIRS.each { |m| FileUtils.mkdir_p(send(m), mode: 0o700) unless File.directory?(send(m)) }
        true
      end

      # 1.0.0 kept journal, history, logs, staging and last_known_good.json
      # directly in deployment/: move them where they now belong.
      def migrate_legacy!
        { "journal.json" => journal_path, "last_known_good.json" => last_known_good_path }.each do |old, new|
          o = File.join(@deployment_dir, old)
          File.rename(o, new) if File.file?(o) && !File.exist?(new)
        end
        %w[staging history logs].each do |d|
          o = File.join(@deployment_dir, d)
          next unless File.directory?(o) && !File.symlink?(o)

          Dir.each_child(o) do |c|
            dst = File.join(engine_dir, d, c)
            File.rename(File.join(o, c), dst) unless File.exist?(dst)
          end
          Dir.rmdir(o) if Dir.empty?(o)
        end
      rescue SystemCallError => e
        Log.warn("deployment: could not move 1.0.0 deployment state (#{e.message})")
      end

      # Joins relative path segments beneath root and rejects any traversal
      # outside root.
      def safe_join!(root, *parts)
        base = File.expand_path(root)
        parts.each do |part|
          s = part.to_s
          raise ValidationError, "invalid path component: #{s.inspect}" if s.empty? || s.include?("\0")
          raise ValidationError, "directory traversal refused: #{s}" if s.start_with?("/") || s.split(%r{[/\\]}).include?("..")
        end
        target = File.expand_path(File.join(base, *parts.map(&:to_s)))
        unless target == base || target.start_with?("#{base}/")
          raise ValidationError, "path escapes root #{base}: #{target}"
        end

        target
      end

      def valid_release_id?(id)
        id.is_a?(String) && RELEASE_ID_PATTERN.match?(id) && !id.include?("..")
      end

      def sanitize_release_id(raw)
        clean = raw.to_s.gsub(/[^A-Za-z0-9._-]+/, "-").gsub(/\.\.+/, ".").gsub(/\A[.-]+|[.-]+\z/, "")
        clean = "release-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}" if clean.empty?
        clean[0, 96]
      end

      def release_path(id)
        raise ValidationError, "invalid release id: #{id.inspect}" unless valid_release_id?(id)

        safe_join!(@releases_dir, id)
      end

      def staged_path(id)
        raise ValidationError, "invalid release id: #{id.inspect}" unless valid_release_id?(id)

        safe_join!(staging_dir, id)
      end

      def list_releases
        return [] unless File.directory?(@releases_dir)

        Dir.children(@releases_dir)
           .select { |n| valid_release_id?(n) && File.directory?(File.join(@releases_dir, n)) }
           .sort_by { |n| File.mtime(File.join(@releases_dir, n)) }
           .reverse
      end

      def list_staged
        return [] unless File.directory?(staging_dir)

        Dir.children(staging_dir)
           .select { |n| valid_release_id?(n) && File.directory?(File.join(staging_dir, n)) }
           .sort_by { |n| File.mtime(File.join(staging_dir, n)) }
           .reverse
      end

      def current_release_path
        return nil unless File.symlink?(@current_link)

        File.realpath(@current_link)
      rescue SystemCallError
        nil
      end

      def current_release_id
        p = current_release_path
        return nil unless p && p.start_with?("#{File.expand_path(@releases_dir)}/")

        File.basename(p)
      end

      # Promotes a staged directory into releases/<id>. A release id that
      # already exists is never replaced: the same verified tree is reused,
      # different content under the same id is refused. With a digest, the
      # staged tree must still be exactly what was validated.
      def promote_staged!(id, digest: nil)
        src = staged_path(id)
        dst = release_path(id)
        if File.directory?(dst)
          existing = Manifest.digest(dst)
          want = digest || (File.directory?(src) ? Manifest.digest(src) : existing)
          unless existing == want
            raise ValidationError, "release #{id} already exists with different content; refusing to overwrite a verified release " \
                                   "(stage it under a new id)"
          end
          Manifest.remove_tree!(src) if File.directory?(src)
          return dst
        end
        raise ValidationError, "staged release not found: #{id}" unless File.directory?(src)
        if digest && (now = Manifest.digest(src)) != digest
          raise ValidationError, "staged release #{id} changed after it was validated (#{now[0, 12]} != #{digest[0, 12]}); validate it again"
        end

        FileUtils.mkdir_p(@releases_dir)
        File.rename(src, dst)
        Manifest.freeze_tree!(dst)
        dst
      end

      # Atomically points `current` symlink at releases/<id>.
      # Uses a temporary symlink + File.rename so readers never observe a
      # missing `current` path.
      def activate!(id)
        target = release_path(id)
        raise ValidationError, "release does not exist: #{id}" unless File.directory?(target)

        ensure_directories!
        parent = File.dirname(@current_link)
        FileUtils.mkdir_p(parent)
        tmp_link = File.join(parent, ".current.tmp.#{Process.pid}.#{SecureRandom.hex(4)}")
        FileUtils.rm_f(tmp_link)
        File.symlink(target, tmp_link)
        if File.directory?(@current_link) && !File.symlink?(@current_link)
          FileUtils.rm_f(tmp_link)
          raise ValidationError, "current path #{@current_link} is a real directory, not a symlink; refusing to overwrite"
        end
        File.rename(tmp_link, @current_link)
        target
      rescue StandardError
        FileUtils.rm_f(tmp_link) if tmp_link && File.symlink?(tmp_link)
        raise
      end

      def executable_for(release_id = nil)
        dir = release_id ? release_path(release_id) : (current_release_path || YamiMUD::ROOT)
        File.join(dir, "bin", "yamimud")
      end

      # Never removes the running release, the target of `current`, the
      # last known good release, the baseline, or anything a deployment in
      # flight may need to fall back to (keep).
      def prune_releases!(retention:, keep: [])
        retention = [retention.to_i, 2].max
        protected_ids = (Array(keep).compact + [current_release_id, running_release_id].compact).uniq
        existing = list_releases
        return [] if existing.size <= retention

        removable = existing.drop(retention) - protected_ids
        removable.each { |id| Manifest.remove_tree!(release_path(id)) }
        removable
      end

      # The release this process was started from (its ROOT), if managed.
      def running_release_id
        root = File.realpath(YamiMUD::ROOT)
        rel = File.realpath(@releases_dir)
        root.start_with?("#{rel}/") ? root.delete_prefix("#{rel}/").split("/").first : nil
      rescue SystemCallError
        nil
      end

      # Exclusive file lock preventing simultaneous deployments across threads
      # and processes.
      def with_lock(what: "deployment")
        f = acquire_lock(what: what)
        yield
      ensure
        release_lock(f)
      end

      # The lock as an open file, for a holder that keeps it past a block
      # (a deployment keeps it across its copyover: the descriptor is
      # inherited by the new process, which releases it once the release
      # is verified or rolled back).
      def acquire_lock(what: "deployment")
        ensure_engine_directories!
        f = File.open(lock_path, File::RDWR | File::CREAT, 0o600)
        unless f.flock(File::LOCK_EX | File::LOCK_NB)
          holder = (f.read.to_s.strip rescue "")
          f.close
          raise Error, "another deployment is already in progress (#{holder.empty? ? 'locked' : holder})"
        end
        f.truncate(0)
        f.write("#{what} by pid #{Process.pid} at #{Time.now.utc.iso8601}\n")
        f.flush
        f
      end

      def release_lock(f)
        return unless f && !f.closed?

        # (unlocked, not only closed: a child process may carry the same
        # descriptor, and the lock lasts as long as any copy is open)
        f.flock(File::LOCK_UN)
      rescue SystemCallError, IOError, NoMethodError => e
        Log.error("the deployment lock could not be released: #{e.class}: #{e.message}")
      ensure
        f.close if f && !f.closed?
      end

      def locked?
        return false unless File.exist?(lock_path)

        File.open(lock_path, File::RDONLY) do |f|
          got = f.flock(File::LOCK_EX | File::LOCK_NB)
          f.flock(File::LOCK_UN) if got
          !got
        end
      rescue Errno::ENOENT
        false
      end

      private

      def resolve_dir(path)
        File.expand_path(path.to_s, @base_dir)
      end
    end
  end
end
