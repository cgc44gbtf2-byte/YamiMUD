# frozen_string_literal: true

module YamiMUD
  module Content
    # Content pinning: the operator records the SHA-256 of each approved
    # content pack (`bin/yamimud --pin-content`), and the engine refuses to
    # evaluate a pack whose files no longer match: at boot, on `reload` and
    # in the copyover preflight. Someone who can change files in the content
    # directory (a deploy mistake, a compromised builder workflow) therefore
    # cannot get new Ruby executed without the operator re-pinning it.
    #
    # game.content_pinning:
    #   auto      enforce when data/content.lock exists (default)
    #   required  refuse to load any pack unless it is pinned
    #   off       never check
    module Pinning
      LOCK = "content.lock"

      module_function

      # Digest over every regular file in the pack, by relative path.
      def digest(dir)
        files = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).sort.select { |f| File.file?(File.join(dir, f)) }
        lines = files.map { |f| "#{f}\0#{OpenSSL::Digest::SHA256.file(File.join(dir, f)).hexdigest}\n" }
        [OpenSSL::Digest::SHA256.hexdigest(lines.join), files.size]
      end

      def lock_path(config) = File.join(config.path_for("storage.data_dir"), LOCK)

      def read_lock(config)
        path = lock_path(config)
        File.exist?(path) ? JSON.parse(File.read(path)) : nil
      end

      # Writes the lock for the given packs (CLI). Returns the lock hash.
      def pin!(config, names, loader_dirs)
        packs = names.to_h do |name|
          sha, count = digest(loader_dirs.fetch(name))
          [name, { "sha256" => sha, "files" => count }]
        end
        lock = { "version" => 1, "pinned_at" => Time.now.utc.iso8601, "packs" => packs }
        FileUtils.mkdir_p(File.dirname(lock_path(config)), mode: 0o700)
        AtomicFile.write(lock_path(config), JSON.pretty_generate(lock), fsync: true)
        lock
      end

      # Raises ContentError if policy forbids loading the pack in `dir`.
      def verify!(config, name, dir)
        mode = config["game.content_pinning"].to_s
        return if mode == "off"

        lock = read_lock(config)
        if lock.nil?
          raise ContentError, "content pack #{name} is not pinned (game.content_pinning is 'required'; " \
                              "run bin/yamimud --pin-content)" if mode == "required"

          return
        end
        entry = lock.dig("packs", name)
        raise ContentError, "content pack #{name} is not in #{LOCK}; run bin/yamimud --pin-content to approve it" unless entry

        sha, = digest(dir)
        return if OpenSSL.fixed_length_secure_compare(sha, entry["sha256"].to_s.ljust(sha.size)[0, sha.size])

        raise ContentError, "content pack #{name} has changed since it was pinned at #{lock['pinned_at']}; " \
                            "refusing to run unapproved code (run bin/yamimud --pin-content to approve)"
      end
    end
  end
end
