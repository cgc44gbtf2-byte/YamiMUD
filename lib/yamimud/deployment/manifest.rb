# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The identity of a release tree: every regular file's relative path,
    # mode class (executable or not) and SHA-256, digested together. A
    # validated release is bound to this digest: approval, activation and
    # promotion all recompute it and refuse a tree that changed since it
    # was validated, and a release id that already names a verified tree is
    # never reused for different content.
    module Manifest
      # Paths that are never part of a release's identity (they are
      # runtime state, never shipped).
      IGNORED = %r{\A(?:\.git|data|backups|log|tmp|deployment|releases|shared|current)(?:/|\z)}

      module_function

      # Returns {"digest", "files", "bytes", "entries" => {rel => [sha, exec]}}.
      # Refuses anything but regular files and directories (a symlink or a
      # device in a release tree is never trusted).
      def compute(dir)
        root = File.realpath(dir)
        entries = {}
        bytes = 0
        walk(root, "") do |rel, full, st|
          next if IGNORED.match?(rel)

          raise ValidationError, "release tree contains a #{st.ftype} (#{rel}); only files and directories are allowed" unless st.file? || st.directory?
          next if st.directory?

          sha = Digest::SHA256.file(full).hexdigest
          bytes += st.size
          entries[rel] = [sha, (st.mode & 0o111).positive?]
        end
        lines = entries.keys.sort.map { |rel| "#{rel}\0#{entries[rel][0]}\0#{entries[rel][1] ? 'x' : '-'}\n" }
        { "digest" => Digest::SHA256.hexdigest(lines.join), "files" => entries.size, "bytes" => bytes, "entries" => entries }
      end

      def digest(dir) = compute(dir)["digest"]

      # Files that differ between a manifest and a tree (for a clear error).
      def changes(manifest, dir)
        now = compute(dir)["entries"]
        was = manifest["entries"] || {}
        ((was.keys | now.keys).reject { |k| was[k] == now[k] }).sort
      end

      def walk(root, rel, &blk)
        Dir.each_child(rel.empty? ? root : File.join(root, rel)).sort.each do |name|
          r = rel.empty? ? name : "#{rel}/#{name}"
          full = File.join(root, r)
          st = File.lstat(full)
          yield r, full, st
          walk(root, r, &blk) if st.directory? && !IGNORED.match?(r)
        end
      end

      # Makes a promoted release tree read-only (files 0444/0555, dirs 0555)
      # so neither the engine nor a mistake can change it after it was
      # verified. Removal by retention first restores write permission.
      def freeze_tree!(dir)
        walk(File.realpath(dir), "") do |_rel, full, st|
          next if st.symlink?

          File.chmod(st.directory? || (st.mode & 0o111).positive? ? 0o555 : 0o444, full)
        end
        File.chmod(0o555, dir)
      end

      def thaw_tree!(dir)
        return unless File.directory?(dir)

        File.chmod(0o755, dir)
        walk(File.realpath(dir), "") do |_rel, full, st|
          next if st.symlink?

          File.chmod(st.directory? ? 0o755 : 0o644 | (st.mode & 0o111), full)
        end
      end

      def remove_tree!(dir)
        thaw_tree!(dir)
        FileUtils.rm_rf(dir)
      end
    end
  end
end
