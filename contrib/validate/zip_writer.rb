# frozen_string_literal: true

require "zlib"

# Writes an ordinary ZIP with Ruby's standard library alone (rake release):
# deflated, Unix modes kept, the same bytes for the same files.
module ZipWriter
  module_function

  DATE = ((2026 - 1980) << 9) | (1 << 5) | 1 # (fixed: archives of the same tree are the same)

  # entries: [[name in the archive, file on disk], ...]
  def write(path, entries)
    raise ArgumentError, "too many files for an ordinary ZIP" if entries.size >= 0xffff

    File.open(path, "wb") do |io|
      dir = entries.map do |name, file|
        body = File.binread(file)
        z = Zlib::Deflate.new(9, -Zlib::MAX_WBITS)
        packed = z.deflate(body, Zlib::FINISH)
        z.close
        at = io.pos
        name = name.b
        facts = [20, 0x800, 8, 0, DATE, Zlib.crc32(body), packed.bytesize, body.bytesize, name.bytesize]
        io << ["PK\x03\x04", *facts, 0].pack("a4vvvvvVVVvv") << name << packed
        mode = 0o100000 | (File.stat(file).mode & 0o111 == 0 ? 0o644 : 0o755)
        ["PK\x01\x02", (3 << 8) | 20, *facts, 0, 0, 0, 0, mode << 16, at].pack("a4vvvvvvVVVvvvvvVV") + name
      end.join
      start = io.pos
      io << dir << ["PK\x05\x06", 0, 0, entries.size, entries.size, dir.bytesize, start, 0].pack("a4vvvvVVv")
    end
  end
end
