# frozen_string_literal: true

module YamiMUD
  # The maintenance lock (1.0.0): <data>.maintenance.lock, beside the data
  # directory rather than in it, so it survives the directory being swapped
  # out by a restore. Whoever replaces or first opens the data directory
  # holds it:
  #
  #   a restore (BackupManager#restore!), from its first check to the swap;
  #   recovery of an interrupted restore (BackupManager.recover_interrupted!);
  #   a server starting, until it holds its own data lock (yamimud.lock).
  #
  # So two restores never run at once, and a server never opens (or creates)
  # the data directory while a restore is changing it. A restore also
  # refuses while a server holds the data lock; a server can't start between
  # that check and the swap, since starting needs this lock.
  #
  # Locks are advisory flock(2) locks, released when the process ends (a
  # crash leaves nothing to clean up). Within one process the lock is
  # re-entrant: a restore runs recovery while holding it.
  module MaintenanceLock
    HELD = {} # path => [File, depth]
    MUTEX = Mutex.new

    module_function

    def path(data_dir) = "#{File.expand_path(data_dir)}.maintenance.lock"

    # Runs the block holding the lock; raises StorageError at once if
    # another process holds it.
    def hold(data_dir, what: "maintenance")
      p = path(data_dir)
      MUTEX.synchronize do
        if (h = HELD[p])
          h[1] += 1
        else
          FileUtils.mkdir_p(File.dirname(p))
          f = File.open(p, File::RDWR | File::CREAT, 0o600)
          unless f.flock(File::LOCK_EX | File::LOCK_NB)
            holder = (f.read.to_s.strip rescue "")
            f.close
            raise StorageError, "#{File.expand_path(data_dir)} is busy (#{holder.empty? ? 'another restore or server start' : holder}); " \
                                "#{what} refused. Nothing was changed."
          end
          f.truncate(0)
          f.write("#{what} by process #{Process.pid}")
          f.flush
          HELD[p] = [f, 1]
        end
      end
      yield
    ensure
      MUTEX.synchronize do
        if (h = HELD[p]) && (h[1] -= 1).zero?
          HELD.delete(p)
          h[0].flock(File::LOCK_UN) rescue nil
          h[0].close rescue nil
        end
      end
    end

    def held?(data_dir) = MUTEX.synchronize { HELD.key?(path(data_dir)) }

    # Takes the lock for the rest of this process (offline tools: --fsck,
    # --create-owner, --set-role), released when it exits. Holds within
    # it (a restore's recovery) are re-entrant as usual.
    def acquire!(data_dir, what:)
      entered = false
      hold(data_dir, what: what) do
        entered = true
        MUTEX.synchronize { HELD[path(data_dir)][1] += 1 } # (never back to zero: kept until exit)
      end
      entered
    end

    # Whether a running server holds the data directory's own lock.
    def server_running?(data_dir)
      lock = File.join(File.expand_path(data_dir), Engine::LOCK)
      return false unless File.exist?(lock)

      File.open(lock, File::RDONLY) do |f|
        got = f.flock(File::LOCK_EX | File::LOCK_NB)
        f.flock(File::LOCK_UN) if got
        !got
      end
    rescue Errno::ENOENT
      false
    end
  end
end
