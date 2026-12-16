# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Consistent snapshots of the production data directory, for
    # validation (a candidate runs against a copy, never the real data) and
    # for pre-deployment backups.
    #
    # Taking one (capture!) is coordinated with the persistence writer: it
    # runs as a job on the writer thread, so every save queued before it is
    # on disk first and none queued after it is, and it holds the store's
    # commit lock while it records the files, so no synchronous commit can
    # interleave. It is cheap: the store replaces files only by rename
    # (AtomicFile), never in place, so a document's file is hard-linked (its
    # inode never changes afterwards); files that are written in place (the
    # write-ahead journal, markers) are copied. Gameplay continues
    # meanwhile: reads never wait (Store's commit lock is not the read
    # lock) and queued writes stay visible to them; only commits wait, and
    # a synchronous save waits for the capture to end (with hard links,
    # about 0.5 s for 20,000 documents; a full copy when the data directory
    # is on another filesystem than deployment/).
    #
    # Everything slow happens later, off the writer and the game loop (a
    # background worker): materialize! copies the snapshot into an isolated
    # directory, hashing every file on the way and checking that the
    # snapshot's own files didn't change (size, inode) since they were
    # recorded; the copy's manifest is the snapshot's integrity record.
    # Candidates only ever see that copy: a hard link is never handed to
    # candidate code (an in-place write through it would reach production).
    module Snapshot
      # Never part of a snapshot (in-place runtime files, locks).
      SKIP = ->(rel) { rel.split("/").first.start_with?(".") || rel.end_with?(".lock") || %w[running.pid copyover.json].include?(rel) }
      # Written in place: always copied, never linked.
      COPY = ->(rel) { rel.start_with?("journal/") || !rel.end_with?(".json") }

      module_function

      # On the writer thread (or inline in tests and offline tools). Returns
      # the snapshot record (also written to <dest>.json).
      def capture!(store, data_dir, dest)
        data_dir = File.expand_path(data_dir)
        raise StorageError, "snapshot destination #{dest} already exists" if File.exist?(dest)

        tmp = "#{dest}.partial"
        FileUtils.rm_rf(tmp)
        FileUtils.mkdir_p(tmp, mode: 0o700)
        entries = {}
        linked = copied = 0
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        hold = store.respond_to?(:quiesced) ? store.method(:quiesced) : ->(&b) { b.call }
        hold.call do
          walk(data_dir) do |rel, full, st|
            next if SKIP.(rel)

            target = File.join(tmp, rel)
            FileUtils.mkdir_p(File.dirname(target), mode: 0o700)
            if COPY.(rel) || !link(full, target)
              FileUtils.cp(full, target, preserve: true)
              copied += 1
              cst = File.stat(target)
              entries[rel] = { "size" => cst.size, "ino" => cst.ino, "linked" => false }
            else
              linked += 1
              entries[rel] = { "size" => st.size, "ino" => st.ino, "linked" => true }
            end
          end
        end
        File.rename(tmp, dest)
        rec = { "path" => dest, "data_dir" => data_dir, "taken_at" => Time.now.utc.iso8601, "files" => entries.size,
                "linked" => linked, "copied" => copied, "bytes" => entries.sum { |_, e| e["size"] },
                "capture_ms" => ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(1),
                "schema" => schema_of(dest), "entries" => entries }
        AtomicFile.write("#{dest}.json", JSON.generate(rec), fsync: false)
        rec
      rescue StandardError
        FileUtils.rm_rf(tmp) if tmp
        raise
      end

      def link(src, dst)
        File.link(src, dst)
        true
      rescue SystemCallError
        false # another filesystem, or not permitted: copy instead
      end

      def walk(root, rel = "", &blk)
        dir = rel.empty? ? root : File.join(root, rel)
        Dir.each_child(dir).sort.each do |name|
          r = rel.empty? ? name : "#{rel}/#{name}"
          full = File.join(root, r)
          st = File.lstat(full)
          if st.directory?
            walk(root, r, &blk) unless SKIP.(r)
          elsif st.file?
            yield r, full, st
          end
        end
      end

      def schema_of(dir)
        doc = JSON.parse(File.read(File.join(dir, Migrator::META)))
        doc.is_a?(Hash) ? doc["schema"] : nil
      rescue StandardError
        nil
      end

      def read_record(dest)
        JSON.parse(File.read("#{dest}.json"))
      rescue StandardError
        nil
      end

      # Off the loop (a worker): copies the snapshot into dest (a new,
      # independent copy), verifying it. Returns the integrity record:
      # {"ok", "files", "bytes", "digest", "problems"}. cancel: polled.
      def materialize!(snapshot_dir, dest, cancel: nil)
        rec = read_record(snapshot_dir) or raise StorageError, "snapshot #{snapshot_dir} has no record"
        problems = []
        FileUtils.mkdir_p(dest, mode: 0o700)
        lines = []
        bytes = 0
        rec["entries"].sort.each do |rel, e|
          raise Error, "cancelled" if cancel&.call

          src = File.join(snapshot_dir, rel)
          st = File.lstat(src)
          unless st.file? && st.size == e["size"] && st.ino == e["ino"]
            problems << "#{rel} changed after the snapshot was taken"
            next
          end
          out = File.join(dest, rel)
          FileUtils.mkdir_p(File.dirname(out), mode: 0o700)
          sha = Digest::SHA256.new
          File.open(src, "rb") do |i|
            File.open(out, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |o|
              while (chunk = i.read(1 << 16))
                sha << chunk
                o.write(chunk)
              end
            end
          end
          copy = Digest::SHA256.file(out).hexdigest
          problems << "#{rel} differs from the snapshot after copying" unless copy == sha.hexdigest
          bytes += st.size
          lines << "#{rel}\0#{copy}\n"
        end
        extra = Dir.glob("**/*", File::FNM_DOTMATCH, base: snapshot_dir).select { |r| File.file?(File.join(snapshot_dir, r)) } - rec["entries"].keys
        problems << "unexpected file(s) in the snapshot: #{extra.first(3).join(', ')}" unless extra.empty?
        { "ok" => problems.empty?, "files" => rec["entries"].size, "bytes" => bytes, "digest" => Digest::SHA256.hexdigest(lines.join),
          "schema" => rec["schema"], "taken_at" => rec["taken_at"], "problems" => problems.first(10) }
      end

      # Removes a snapshot (its links and copies) and its record.
      def remove!(snapshot_dir)
        FileUtils.rm_rf(snapshot_dir)
        FileUtils.rm_rf("#{snapshot_dir}.partial")
        FileUtils.rm_f("#{snapshot_dir}.json")
      end
    end
  end
end
