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
    #       staging/ history/ logs/
    #
    # Production data, configuration, credentials, player saves, custom packs,
    # TLS certificates, and backups live under shared/ (or the configured
    # production paths) and are never overwritten when activating a release.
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

      def staging_dir = File.join(@deployment_dir, "staging")
      def history_dir = File.join(@deployment_dir, "history")
      def logs_dir = File.join(@deployment_dir, "logs")
      def journal_path = File.join(@deployment_dir, "journal.json")
      def last_known_good_path = File.join(@deployment_dir, "last_known_good.json")
      def lock_path = File.join(@deployment_dir, "deployment.lock")

      def shared_config_dir = File.join(@shared_dir, "config")
      def shared_data_dir = File.join(@shared_dir, "data")
      def shared_backups_dir = File.join(@shared_dir, "backups")
      def shared_logs_dir = File.join(@shared_dir, "logs")
      def custom_packs_dir = File.join(@shared_dir, "custom_packs")
      def secrets_dir = File.join(@shared_dir, "secrets")

      def ensure_directories!
        [
          @releases_dir, @shared_dir, @deployment_dir,
          staging_dir, history_dir, logs_dir,
          shared_config_dir, shared_data_dir, shared_backups_dir,
          shared_logs_dir, custom_packs_dir
        ].each { |d| FileUtils.mkdir_p(d) }
        FileUtils.mkdir_p(secrets_dir, mode: 0o700)
        File.chmod(0o700, secrets_dir) if @config["security.restrict_permissions"] && File.directory?(secrets_dir)
        true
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

      # Atomically promotes a staged directory into releases/<id>.
      def promote_staged!(id)
        src = staged_path(id)
        raise ValidationError, "staged release not found: #{id}" unless File.directory?(src)

        dst = release_path(id)
        ensure_directories!
        if File.directory?(dst)
          # If the exact release already exists, replace atomically via a temp swap.
          old = "#{dst}.replaced-#{Process.pid}-#{Time.now.to_i}"
          File.rename(dst, old)
          begin
            File.rename(src, dst)
          rescue StandardError
            File.rename(old, dst) if File.directory?(old) && !File.directory?(dst)
            raise
          end
          FileUtils.rm_rf(old)
        else
          File.rename(src, dst)
        end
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

      def prune_releases!(retention:, keep: [])
        retention = [retention.to_i, 1].max
        protected_ids = (Array(keep).compact + [current_release_id].compact).uniq
        existing = list_releases
        return [] if existing.size <= retention

        removable = existing.drop(retention) - protected_ids
        removable.each do |id|
          FileUtils.rm_rf(release_path(id))
        end
        removable
      end

      # Exclusive file lock preventing simultaneous deployments across threads
      # and processes.
      def with_lock(what: "deployment")
        ensure_directories!
        f = File.open(lock_path, File::RDWR | File::CREAT, 0o600)
        unless f.flock(File::LOCK_EX | File::LOCK_NB)
          holder = (f.read.to_s.strip rescue "")
          f.close
          raise Error, "another deployment is already in progress (#{holder.empty? ? 'locked' : holder})"
        end
        f.truncate(0)
        f.write("#{what} by pid #{Process.pid} at #{Time.now.utc.iso8601}\n")
        f.flush
        yield
      ensure
        if f && !f.closed?
          f.flock(File::LOCK_UN) rescue nil
          f.close rescue nil
        end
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
