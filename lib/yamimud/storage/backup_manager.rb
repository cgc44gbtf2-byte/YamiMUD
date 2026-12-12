# frozen_string_literal: true

module YamiMUD
  # Timestamped snapshots of the data directory with retention pruning.
  # Snapshots are built in a hidden ".partial" directory and renamed into
  # place, so an interrupted backup never looks like a valid one.
  class BackupManager
    NAME_PATTERN = /\A\d{8}-\d{6}-\d{3}-[a-z0-9_-]*\z/i

    attr_reader :backup_dir, :data_dir, :retention

    def initialize(data_dir:, backup_dir:, retention: 24)
      @data_dir = File.expand_path(data_dir)
      @backup_dir = File.expand_path(backup_dir)
      @retention = retention
      raise ConfigError, "backup_dir must not be inside data_dir" if @backup_dir.start_with?("#{@data_dir}/")
    end

    def snapshot!(label = "auto")
      FileUtils.mkdir_p(@backup_dir)
      safe = label.to_s.downcase.gsub(/[^a-z0-9_-]/, "")[0, 32]
      name = "#{Time.now.utc.strftime('%Y%m%d-%H%M%S-%L')}-#{safe}"
      tmp = File.join(@backup_dir, ".#{name}.partial")
      FileUtils.mkdir_p(tmp)
      if File.directory?(@data_dir)
        Dir.children(@data_dir).each do |entry|
          next if entry.start_with?(".") || entry.end_with?(".lock")

          FileUtils.cp_r(File.join(@data_dir, entry), tmp)
        end
      end
      final = File.join(@backup_dir, name)
      File.rename(tmp, final)
      prune!
      final
    rescue StandardError
      FileUtils.rm_rf(tmp) if tmp
      raise
    end

    def list
      return [] unless File.directory?(@backup_dir)

      Dir.children(@backup_dir).select { |n| NAME_PATTERN.match?(n) }.sort
    end

    def prune!
      Dir.glob(File.join(@backup_dir, ".*.partial")).each { |d| FileUtils.rm_rf(d) }
      names = list
      names.first([names.size - @retention, 0].max).each { |n| FileUtils.rm_rf(File.join(@backup_dir, n)) }
    end

    # Offline restore: moves the current data directory aside and copies the
    # snapshot into place. Must not be called while a server is running.
    # What a backup holds (0.29.0): schema, snapshot, counts and size, for
    # choosing one to restore.
    def info(name)
      raise StorageError, "no such backup: #{name}" unless list.include?(name)

      dir = File.join(@backup_dir, name)
      meta = begin
        JSON.parse(File.read(File.join(dir, Migrator::META)))
      rescue Errno::ENOENT, JSON::ParserError
        {}
      end
      files = Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH).select { |f| File.file?(f) }
      { "name" => name, "label" => name.split("-", 4)[3].to_s,
        "taken_at" => Time.strptime(name[0, 19], "%Y%m%d-%H%M%S-%L").utc.iso8601,
        "schema" => meta["schema"] || (files.empty? ? nil : 1), "snapshot" => meta["snapshot_seq"],
        "players" => Dir.glob(File.join(dir, "players", "*.json")).size,
        "accounts" => Dir.glob(File.join(dir, "accounts", "*.json")).size,
        "bytes" => files.sum { |f| File.size(f) } }
    end

    # Checks a backup's consistency without touching it: the data
    # directory check (Fsck) on a temporary copy. Returns the Fsck.
    def check(name)
      info(name)
      Dir.mktmpdir("yamimud-backup-check") do |tmp|
        copy = File.join(tmp, "data")
        FileUtils.cp_r(File.join(@backup_dir, name), copy)
        Fsck.new(Store.new(copy, fsync: false)).run
      end
    end

    def restore!(name)
      raise StorageError, "no such backup: #{name}" unless list.include?(name)

      schema = info(name)["schema"].to_i
      if schema > Migrator::CURRENT
        raise StorageError, "backup #{name} is schema #{schema}, newer than this engine (#{Migrator::CURRENT}); " \
                            "restore it with the release that wrote it. Nothing was changed."
      end

      aside = nil
      if File.directory?(@data_dir)
        aside = "#{@data_dir}.pre-restore-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}"
        File.rename(@data_dir, aside)
      end
      FileUtils.cp_r(File.join(@backup_dir, name), @data_dir)
      aside
    end
  end
end
