# frozen_string_literal: true

module YamiMUD
  # Crash-safe file replacement: write to a temporary file in the same
  # directory, fsync it, rename it over the target, then fsync the directory.
  # Readers therefore always see either the complete old file or the complete
  # new file, never a partial write.
  #
  # The previous version is kept as ".<name>.prev" (a hard link, so it costs
  # no copy) to recover from a file corrupted later by the disk or by hand.
  # Files are created owner-only (0600): they hold password hashes.
  module AtomicFile
    MODE = 0o600

    module_function

    def write(path, data, fsync: true, keep_previous: true)
      dir = File.dirname(path)
      FileUtils.mkdir_p(dir, mode: 0o700)
      tmp = File.join(dir, ".#{File.basename(path)}.#{Process.pid}.#{SecureRandom.hex(4)}.tmp")
      Faults.check!(:atomic_write, path: path)
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, MODE) do |f|
        f.write(data)
        f.flush
        f.fsync if fsync
      end
      Faults.check!(:atomic_rename, path: path)
      preserve_previous(path) if keep_previous
      File.rename(tmp, path)
      fsync_dir(dir) if fsync
      path
    rescue StandardError
      FileUtils.rm_f(tmp) if tmp
      raise
    end

    def previous_path(path) = File.join(File.dirname(path), ".#{File.basename(path)}.prev")

    def preserve_previous(path)
      return unless File.file?(path)

      prev = previous_path(path)
      FileUtils.rm_f(prev)
      File.link(path, prev)
    rescue SystemCallError
      nil # hard links unsupported: no previous version kept
    end

    def fsync_dir(dir)
      File.open(dir, File::RDONLY, &:fsync)
    rescue SystemCallError, IOError
      nil # not supported on every platform/filesystem
    end
  end
end
