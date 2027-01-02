# frozen_string_literal: true

require "zlib"

module YamiMUD
  module Deployment
    # A small, bounded reader of ordinary ZIP archives (1.1.0), so that a
    # release can be brought in as a .zip with Ruby's standard library
    # alone. It yields entries that look like tar entries, and
    # Deployment::Archive applies the same checks and limits to both.
    #
    # The central directory decides what is there; each local header must
    # agree with it, nothing may lie on top of anything else, and every
    # file's size and CRC-32 are checked while it is read. Refused:
    # encryption, ZIP64, several disks, methods other than stored and
    # deflate. Links are reported as links (Archive refuses them).
    class ZipReader
      Header = Struct.new(:typeflag, :size, :linkname, :mode)
      Central = Struct.new(:name, :flags, :method, :crc, :packed, :size, :offset, :mode, :type)

      CHUNK = 64 * 1024
      EOCD = "PK\x05\x06".b
      CENTRAL = "PK\x01\x02".b
      LOCAL = "PK\x03\x04".b
      EOCD_MIN = 22
      CENTRAL_MIN = 46
      LOCAL_MIN = 30
      MAX_DIRECTORY = 32 * 1024 * 1024
      ENCRYPTED = 0x1 | 0x40

      # One entry: header, full_name and read(n), as Gem::Package::TarReader's.
      class Entry
        attr_reader :header, :full_name

        def initialize(io, central, start)
          @io = io
          @central = central
          @pos = start
          @left = central.packed
          @full_name = central.name
          @header = Header.new(central.type, central.size, "", central.mode)
          @inflate = central.method == 8 ? Zlib::Inflate.new(-Zlib::MAX_WBITS) : nil
          @ready = "".b
          @crc = 0
          @given = 0
        end

        # Up to n bytes, or nil at the end (whose size and checksum must be
        # what the directory says).
        def read(n)
          fill while @ready.empty? && !@done
          return finish if @ready.empty?

          out = @ready.slice!(0, n)
          @crc = Zlib.crc32(out, @crc)
          @given += out.bytesize
          raise ValidationError, "archive entry #{@full_name} is larger than its header says" if @given > @central.size

          out
        end

        def close = @inflate&.close

        private

        def fill
          if @left.zero?
            @done = true
            return
          end
          @io.seek(@pos)
          raw = @io.read([CHUNK, @left].min) or raise EOFError, "unexpected end"
          @pos += raw.bytesize
          @left -= raw.bytesize
          return @ready << raw unless @inflate

          # (a block at a time: a tiny file that unpacks to gigabytes is
          # stopped by the size it declared, not by the memory it fills)
          @inflate.inflate(raw) do |out|
            @ready << out
            raise ValidationError, "archive entry #{@full_name} is larger than its header says" if @given + @ready.bytesize > @central.size
          end
          @done = true if @inflate.finished?
        end

        def finish
          return nil if @checked

          @checked = true
          raise ValidationError, "corrupt release archive: #{@full_name} is cut short" if @given != @central.size || (@inflate && !@inflate.finished?)
          raise ValidationError, "corrupt release archive: #{@full_name} fails its checksum" if @crc != @central.crc

          nil
        end
      end

      def self.each_entry(path, &block) = File.open(path, "rb") { |io| new(io).each_entry(&block) }

      def initialize(io)
        @io = io
        @size = io.size
      end

      # Yields each Entry in the order of the directory.
      def each_entry
        list, directory_at = directory
        last = 0
        list.sort_by(&:offset).each do |c|
          start = data_start(c)
          raise ValidationError, "corrupt release archive: #{c.name} overlaps another entry" if c.offset < last
          raise ValidationError, "corrupt release archive: #{c.name} runs past the end" if start + c.packed > directory_at

          last = start + c.packed
          entry = Entry.new(@io, c, start)
          begin
            yield entry
          ensure
            entry.close
          end
        end
      end

      private

      def corrupt!(why) = raise(ValidationError, "corrupt release archive: #{why}")

      def directory
        tail_at = [@size - EOCD_MIN - 65_535, 0].max
        @io.seek(tail_at)
        tail = @io.read.to_s
        at = tail.rindex(EOCD)
        # (the record found must be the one at the end: its comment fills the rest)
        at = at && at.positive? ? tail.rindex(EOCD, at - 1) : nil until at.nil? || (tail.bytesize - at >= EOCD_MIN && at + EOCD_MIN + tail[at + 20, 2].unpack1("v") == tail.bytesize)
        corrupt!("no ZIP directory (is it whole?)") unless at

        disk, start_disk, here, total, length, offset = tail[at + 4, 16].unpack("vvvvVV")
        corrupt!("it is split over several disks") unless disk.zero? && start_disk.zero? && here == total
        raise ValidationError, "ZIP64 archives aren't supported: pack the release as an ordinary .zip or .tar.gz" if total == 0xffff || offset == 0xffffffff || length == 0xffffffff
        corrupt!("its directory is too large") if length > MAX_DIRECTORY
        corrupt!("its directory is outside the file") if offset + length > tail_at + at

        @io.seek(offset)
        raw = @io.read(length).to_s
        list = []
        pos = 0
        total.times do
          corrupt!("its directory is damaged") unless raw[pos, 4] == CENTRAL && raw.bytesize >= pos + CENTRAL_MIN

          list << central(raw, pos)
          pos += CENTRAL_MIN + raw[pos + 28, 6].unpack("vvv").sum
        end
        corrupt!("its directory doesn't add up") unless pos == length
        [list, offset]
      end

      def central(raw, pos)
        made, _need, flags, method, _time, _date, crc, packed, size, nlen = raw[pos + 4, 26].unpack("vvvvvvVVVv")
        external, offset = raw[pos + 38, 8].unpack("VV")
        name = raw[pos + CENTRAL_MIN, nlen].to_s.dup.force_encoding("UTF-8")
        corrupt!("an entry's name is damaged") unless name.bytesize == nlen && name.valid_encoding?
        raise ValidationError, "archive entry #{name} is encrypted (refused)" if (flags & ENCRYPTED).positive?
        raise ValidationError, "archive entry #{name} uses an unsupported compression method (#{method})" unless [0, 8].include?(method)
        raise ValidationError, "ZIP64 archives aren't supported (#{name})" if [packed, size, offset].include?(0xffffffff)
        corrupt!("#{name} has two sizes") if method.zero? && packed != size

        # Unix modes, when the archive was made on one
        unix = (made >> 8) == 3 ? external >> 16 : 0
        type = case unix & 0o170000
               when 0o120000 then "2"
               when 0, 0o100000 then name.end_with?("/") ? "5" : "0"
               when 0o040000 then "5"
               else "?"
               end
        Central.new(name, flags, method, crc, packed, size, offset, unix & 0o777, type)
      end

      # Where an entry's bytes begin: its local header must name the same file.
      def data_start(c)
        @io.seek(c.offset)
        h = @io.read(LOCAL_MIN).to_s
        corrupt!("#{c.name} has no header") unless h.bytesize == LOCAL_MIN && h.start_with?(LOCAL)

        nlen, xlen = h[26, 4].unpack("vv")
        corrupt!("#{c.name} is called something else in its own header") unless @io.read(nlen).to_s.b == c.name.b
        corrupt!("#{c.name} is packed differently in its own header") unless h[8, 2].unpack1("v") == c.method

        c.offset + LOCAL_MIN + nlen + xlen
      end
    end
  end
end
