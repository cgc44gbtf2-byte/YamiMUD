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
      meta = {} unless meta.is_a?(Hash) # (null or not an object: the check reports it)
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
      # (1.0.1) the scratch copy goes inside the backup directory: a
      # sandboxed server (Landlock) can write there, not in /tmp. Its
      # name never matches a backup's.
      FileUtils.mkdir_p(@backup_dir, mode: 0o700)
      Dir.mktmpdir(".check-", @backup_dir) do |tmp|
        copy = File.join(tmp, "data")
        FileUtils.cp_r(File.join(@backup_dir, name), copy)
        Fsck.new(Store.new(copy, fsync: false)).run
      end
    end

    # Offline restore (1.0.0: staged). Must not be called while a server
    # is running. Nothing touches the data directory until the backup has
    # been copied beside it and checked:
    #
    #   1. copy the backup to <data>.restore-staging (same filesystem);
    #   2. check the copy (Fsck): any error, and the staging copy is removed
    #      and nothing has changed;
    #   3. write a journal (<data>.restore-journal), then move the data
    #      directory aside (<data>.pre-restore-<time>) and the staging copy
    #      into its place: two renames;
    #   4. remove the journal.
    #
    # A failure in step 3 moves everything back (rollback). A restore cut
    # off part-way (a crash, a kill) is finished or undone by
    # recover_interrupted!, which the next restore and the engine's start
    # both run first. Returns where the old data went (nil if there was
    # none).
    def restore!(name)
      raise StorageError, "no such backup: #{name}" unless list.include?(name)

      # (1.0.0: one restore at a time, and no server starting meanwhile; see MaintenanceLock)
      MaintenanceLock.hold(@data_dir, what: "restore of #{name}") do
        if MaintenanceLock.server_running?(@data_dir)
          raise StorageError, "the server is running on #{@data_dir}; stop it before restoring. Nothing was changed."
        end

        restore_locked!(name)
      end
    end

    def restore_locked!(name)
      self.class.recover_interrupted!(@data_dir)
      schema = info(name)["schema"].to_i
      if schema > Migrator::CURRENT
        raise StorageError, "backup #{name} is schema #{schema}, newer than this engine (#{Migrator::CURRENT}); " \
                            "restore it with the release that wrote it. Nothing was changed."
      end

      staging = self.class.staging_path(@data_dir)
      FileUtils.rm_rf(staging)
      FileUtils.cp_r(File.join(@backup_dir, name), staging)
      begin
        fsck = Fsck.new(Store.new(staging, fsync: false)).run
      rescue StandardError => e
        FileUtils.rm_rf(staging)
        raise StorageError, "backup #{name} could not be checked (#{e.class}: #{e.message}); nothing was changed."
      end
      unless fsck.errors.zero?
        FileUtils.rm_rf(staging)
        raise StorageError, "backup #{name} failed its check (#{fsck.errors} error#{'s' unless fsck.errors == 1}); " \
                            "nothing was changed. Details: --check-backup #{name}.\n#{fsck.report}"
      end

      # (1.0.10) a new restore epoch; (1.0.11) and a new, unique recovery
      # generation, the epoch above every one the universe has had (the live
      # data's included): fallback transactions written before this restore
      # are never replayed into it without an administrator's decision,
      # however often the same backup is restored
      Store::FallbackJournal.restored!(staging, name, live: (@data_dir if File.directory?(@data_dir)))
      aside = File.directory?(@data_dir) ? "#{@data_dir}#{ASIDE}#{Time.now.utc.strftime('%Y%m%d%H%M%S%L')}" : nil
      journal = self.class.journal_path(@data_dir)
      write_journal(journal, { "version" => 1, "backup" => name, "staging" => staging, "aside" => aside, "state" => "swapping" })
      begin
        File.rename(@data_dir, aside) if aside
        swap_hook&.call # (tests: a failure between the two renames)
        File.rename(staging, @data_dir)
      rescue StandardError, Interrupt
        self.class.rollback!(staging, aside, @data_dir)
        File.delete(journal) if File.exist?(journal)
        raise StorageError, "restore of #{name} failed and was rolled back: #{$!.message}"
      end
      File.delete(journal)
      aside
    end

    ASIDE = ".pre-restore-"

    # (tests only: called between the two renames)
    attr_accessor :swap_hook

    def self.staging_path(data_dir) = "#{File.expand_path(data_dir)}.restore-staging"
    def self.journal_path(data_dir) = "#{File.expand_path(data_dir)}.restore-journal"

    # A restore cut off part-way is put right before anything opens the data
    # directory: if the backup was fully in place, it is kept; otherwise the
    # previous data goes back where it was. Returns what was done (nil if
    # there was nothing to do).
    #
    # Holds the maintenance lock. The journal is trusted only if it is what
    # a restore writes: a JSON object, state "swapping", its staging path
    # this data directory's own, and the moved-aside directory (if any) a
    # <data>.pre-restore-<time> sibling. Anything else (unreadable, null, a
    # list, paths elsewhere) raises and touches nothing, leaving the journal
    # for an operator: recovery renames and deletes directories, and must
    # never be pointed at the wrong ones.
    def self.recover_interrupted!(data_dir)
      data_dir = File.expand_path(data_dir)
      MaintenanceLock.hold(data_dir, what: "restore recovery") do
        journal = journal_path(data_dir)
        unless File.exist?(journal)
          FileUtils.rm_rf(staging_path(data_dir)) if File.directory?(staging_path(data_dir)) # (a copy never swapped in)
          return nil
        end

        j = read_journal!(journal, data_dir)
        staging = staging_path(data_dir)
        aside = j["aside"]
        outcome = if File.directory?(data_dir) && !File.directory?(staging)
                    "completed" # (both renames happened; only the journal was left)
                  else
                    rollback!(staging, aside, data_dir) # (the data directory is the old one, or missing)
                    "rolled back"
                  end
        File.delete(journal) if File.exist?(journal)
        Log.warn("an interrupted restore of #{j['backup'] || 'a backup'} was #{outcome}") rescue nil
        outcome
      end
    end

    def self.read_journal!(journal, data_dir)
      bad = ->(why) { raise StorageError, "#{journal} is not a restore journal this engine wrote (#{why}); nothing was done. Check #{data_dir} and its .pre-restore-* siblings by hand, then remove the journal." }
      j = begin
        JSON.parse(File.read(journal))
      rescue JSON::ParserError, EncodingError => e
        bad.("unreadable: #{e.message[0, 80]}")
      end
      bad.("not a JSON object") unless j.is_a?(Hash)
      bad.("state #{j['state'].inspect}") unless j["state"] == "swapping"
      bad.("staging #{j['staging'].inspect}") unless j["staging"].nil? || File.expand_path(j["staging"].to_s) == staging_path(data_dir)
      aside = j["aside"]
      unless aside.nil? || (aside.is_a?(String) && File.dirname(File.expand_path(aside)) == File.dirname(data_dir) &&
                            File.basename(aside).match?(/\A#{Regexp.escape(File.basename(data_dir) + ASIDE)}[0-9a-z_-]+\z/i))
        bad.("aside #{aside.inspect}")
      end
      j
    end

    private

    def write_journal(path, h)
      File.open(path, "w") do |f|
        f.write(JSON.generate(h))
        f.flush
        f.fsync
      end
    end

    # Puts the previous data back: the half-restored directory (if any) is
    # dropped, the one moved aside returns.
    def self.rollback!(staging, aside, data_dir)
      if aside && File.directory?(aside)
        FileUtils.rm_rf(data_dir) if File.directory?(data_dir)
        File.rename(aside, data_dir)
      end
      FileUtils.rm_rf(staging) if staging && File.directory?(staging)
    end
  end
end
