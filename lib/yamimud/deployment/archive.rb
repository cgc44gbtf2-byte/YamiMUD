# frozen_string_literal: true

require "rubygems/package"
require "zlib"

module YamiMUD
  module Deployment
    # Bounded, streaming extraction of a release: .tar.gz, and (1.1.0) .tar
    # and .zip, told apart by their first bytes. Nothing is read
    # into memory whole: entries are checked from their headers in a first
    # pass (paths, types, sizes, depth, counts, duplicates), then copied in
    # fixed-size chunks in a second, where every limit is enforced again on
    # the bytes actually written. Any refusal removes what was extracted.
    class Archive
      CHUNK = 64 * 1024
      DEFAULT_LIMITS = {
        "max_files" => 20_000,                   # regular files
        "max_entries" => 40_000,                 # every entry: files, directories, metadata headers
        "max_bytes" => 512 * 1024 * 1024,       # uncompressed, all files
        "max_file_bytes" => 64 * 1024 * 1024,   # one file
        "max_depth" => 24,
        "max_path" => 512,
        "timeout" => 300                         # seconds for the whole extraction
      }.freeze
      IGNORED_TYPES = %w[g x].freeze # pax headers: metadata only
      FILE_TYPES = ["0", "\0", "", "7"].freeze
      DIR_TYPE = "5"

      def self.limits_from(config)
        DEFAULT_LIMITS.to_h { |k, v| [k, (config["deployment.archive.#{k}"] || v).to_i] }
      end

      def initialize(limits = {})
        @limits = DEFAULT_LIMITS.merge(limits.transform_keys(&:to_s))
      end

      # Extracts into dest_dir (which must not exist yet, or be empty).
      # GitHub's single wrapper directory is stripped; expect_wrapper (a
      # commit SHA prefix) checks that the archive is the commit asked for.
      # Returns {"files", "bytes", "wrapper"}.
      def extract!(path, dest_dir, expect_commit: nil)
        @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @limits["timeout"]
        raise ValidationError, "staging directory #{dest_dir} already has files" if File.directory?(dest_dir) && !Dir.empty?(dest_dir)

        @format = format_of(path)
        verify_stream!(path) if @format == :gzip
        plan = scan(path)
        if expect_commit && plan[:wrapper]
          short = plan[:wrapper][/-([0-9a-f]{7,40})\z/, 1]
          unless short && expect_commit.to_s.downcase.start_with?(short.downcase)
            raise ValidationError, "archive is not the requested commit (wrapper #{plan[:wrapper]}, expected #{expect_commit.to_s[0, 12]})"
          end
        end
        FileUtils.mkdir_p(dest_dir)
        base = File.realpath(dest_dir)
        written = write(path, plan, base)
        { "files" => plan[:files], "bytes" => written, "wrapper" => plan[:wrapper] }
      rescue Zlib::Error, Gem::Package::Error, EOFError => e
        cleanup(dest_dir)
        raise ValidationError, "corrupt release archive: #{e.message}"
      rescue StandardError
        cleanup(dest_dir)
        raise
      end

      private

      # :zip, :gzip or :tar.
      def format_of(path)
        head = File.binread(path, 512).to_s
        return :zip if head.start_with?("PK\x03\x04".b, "PK\x05\x06".b)
        return :gzip if head.start_with?("\x1f\x8b".b)
        return :tar if head.byteslice(257, 5) == "ustar"

        raise ValidationError, "corrupt release archive: neither a .zip, a .tar.gz nor a .tar"
      end

      def each_entry(path, &block)
        each = lambda do |entry|
          tick!
          block.call(entry)
        end
        case @format
        when :zip then ZipReader.each_entry(path, &each)
        when :tar then File.open(path, "rb") { |io| Gem::Package::TarReader.new(io) { |tar| tar.each(&each) } }
        else
          File.open(path, "rb") do |io|
            Zlib::GzipReader.wrap(io) { |gz| Gem::Package::TarReader.new(gz) { |tar| tar.each(&each) } }
          end
        end
      end

      # The whole compressed stream must be there (a truncated download is
      # refused even when the entries it still holds look complete).
      def verify_stream!(path)
        z = Zlib::Inflate.new(Zlib::MAX_WBITS + 32)
        File.open(path, "rb") do |f|
          while (chunk = f.read(CHUNK))
            z.inflate(chunk) { |_| tick! }
            tick!
          end
        end
        raise ValidationError, "corrupt release archive: the compressed stream is truncated" unless z.finished?
      ensure
        z&.close
      end

      def tick!
        return if Process.clock_gettime(Process::CLOCK_MONOTONIC) < @deadline

        raise ValidationError, "archive extraction timed out after #{@limits['timeout']}s"
      end

      # First pass: headers only.
      def scan(path)
        names = []
        seen = {}
        files = 0
        bytes = 0
        entries = 0
        # (a plain tar has nothing else that shows it was cut off)
        there = @format == :tar ? File.size(path) : nil
        needed = 0
        each_entry(path) do |e|
          h = e.header
          if there
            needed += 512 + (h.size.to_i.fdiv(512).ceil * 512)
            raise ValidationError, "corrupt release archive: it is cut short" if needed > there
          end
          entries += 1
          raise ValidationError, "archive has too many entries (> #{@limits['max_entries']}, directories and metadata included)" if entries > @limits["max_entries"]
          next if IGNORED_TYPES.include?(h.typeflag)

          name = e.full_name.to_s.sub(%r{\A\./}, "")
          next if name.empty? || name == "." || name == "pax_global_header"

          check_name!(name)
          key = name.chomp("/")
          raise ValidationError, "archive contains a duplicate entry: #{key}" if seen[key]

          seen[key] = true
          case h.typeflag
          when "2" then raise ValidationError, "archive contains a symlink (refused): #{name}"
          when "1" then raise ValidationError, "archive contains a hard link (refused): #{name}"
          when DIR_TYPE then names << [key, :dir]
          when *FILE_TYPES
            raise ValidationError, "archive contains a hard link (refused): #{name}" unless h.linkname.to_s.empty?

            size = h.size.to_i
            raise ValidationError, "archive entry #{name} is too large (#{size} > #{@limits['max_file_bytes']} bytes)" if size > @limits["max_file_bytes"]

            files += 1
            bytes += size
            raise ValidationError, "archive has too many files (> #{@limits['max_files']})" if files > @limits["max_files"]
            raise ValidationError, "archive is too large uncompressed (> #{@limits['max_bytes']} bytes)" if bytes > @limits["max_bytes"]

            names << [key, :file]
          else
            raise ValidationError, "archive entry #{name} has an unsupported type (#{h.typeflag.inspect})"
          end
        end
        raise ValidationError, "archive is empty" if files.zero?

        tops = names.map { |n, _| n.split("/").first }.uniq
        wrapper = tops.size == 1 && names.any? { |n, _| n.include?("/") } && !tops.first.start_with?(".") ? tops.first : nil
        names.each do |n, kind|
          rel = strip(n, wrapper)
          next if rel.empty?
          raise ValidationError, "archive entry #{n} is nested too deeply" if rel.count("/") + 1 > @limits["max_depth"]
          raise ValidationError, "archive file #{n} stands where the wrapper directory should be" if kind == :file && rel.empty?
        end
        { files: files, bytes: bytes, wrapper: wrapper, seen: seen, entries: entries }
      end

      def check_name!(name)
        raise ValidationError, "archive entry name is too long: #{name[0, 80]}..." if name.bytesize > @limits["max_path"]
        raise ValidationError, "archive entry has an unsafe name: #{name.inspect}" if name.include?("\0") || name.include?("\\")
        raise ValidationError, "archive contains an absolute path: #{name}" if name.start_with?("/")
        raise ValidationError, "archive contains directory traversal: #{name}" if name.split("/").include?("..")
      end

      def strip(name, wrapper)
        return name unless wrapper
        return "" if name == wrapper

        name.delete_prefix("#{wrapper}/")
      end

      # Second pass: copy, enforcing every limit on what is written.
      def write(path, plan, base)
        total = 0
        count = 0
        entries = 0
        each_entry(path) do |e|
          h = e.header
          entries += 1
          raise ValidationError, "archive has too many entries" if entries > @limits["max_entries"]
          next if IGNORED_TYPES.include?(h.typeflag)

          name = e.full_name.to_s.sub(%r{\A\./}, "").chomp("/")
          next if name.empty? || name == "." || name == "pax_global_header"
          raise ValidationError, "archive changed while it was being extracted (#{name})" unless plan[:seen][name]

          rel = strip(name, plan[:wrapper])
          next if rel.empty?

          target = File.expand_path(rel, base)
          raise ValidationError, "archive entry escapes the staging directory: #{rel}" unless target.start_with?("#{base}/")

          if h.typeflag == DIR_TYPE
            mkdir_inside!(base, target)
            next
          end
          mkdir_inside!(base, File.dirname(target))
          raise ValidationError, "archive entry #{rel} would overwrite an existing path" if File.exist?(target) || File.symlink?(target)

          count += 1
          raise ValidationError, "archive has too many files (> #{@limits['max_files']})" if count > @limits["max_files"]

          size = 0
          File.open(target, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600) do |out|
            while (chunk = e.read(CHUNK))
              size += chunk.bytesize
              total += chunk.bytesize
              raise ValidationError, "archive entry #{rel} is larger than its header says" if size > h.size.to_i
              raise ValidationError, "archive entry #{rel} is too large" if size > @limits["max_file_bytes"]
              raise ValidationError, "archive is too large uncompressed" if total > @limits["max_bytes"]

              out.write(chunk)
              tick!
            end
          end
          raise ValidationError, "corrupt release archive: #{rel} is cut short" if size < h.size.to_i

          exec_bit = (h.mode.to_i & 0o111).positive? || rel.start_with?("bin/")
          File.chmod(exec_bit ? 0o755 : 0o644, target)
        end
        total
      end

      # Creates dir (and parents) under base without following any symlink.
      def mkdir_inside!(base, dir)
        rel = dir == base ? "" : dir.delete_prefix("#{base}/")
        cur = base
        rel.split("/").each do |part|
          next if part.empty?

          cur = File.join(cur, part)
          if File.symlink?(cur)
            raise ValidationError, "archive path #{rel} passes through a symlink"
          elsif File.exist?(cur)
            raise ValidationError, "archive path #{rel} passes through a file" unless File.directory?(cur)
          else
            Dir.mkdir(cur, 0o755)
          end
        end
      end

      def cleanup(dest_dir)
        FileUtils.rm_rf(dest_dir) if dest_dir && File.directory?(dest_dir)
      end
    end
  end
end
