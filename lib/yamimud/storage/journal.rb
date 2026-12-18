# frozen_string_literal: true

module YamiMUD
  # Append-only write-ahead journal (JSON lines, each prefixed with a CRC32).
  #
  # A transaction is recorded as:
  #   begin -> write/delete ops (full payload + SHA-256) -> commit -> applied
  #
  # Recovery rules:
  # * committed but not applied transactions are replayed (ops are idempotent
  #   full-file writes), after verifying every payload's SHA-256;
  # * transactions without a commit record are discarded;
  # * a torn final line (crash mid-append) is normal and ignored;
  # * any other unreadable line is corruption: the journal is copied to
  #   journal/corrupt-<time>.jsonl for inspection and only the intact prefix
  #   is trusted.
  #
  # A failed append (e.g. disk full) truncates the file back to its previous
  # length so a partial record can never sit in the middle of the journal.
  #
  # Record framing (format 3): "<crc32 of header>\t<JSON header>\n" and, for
  # writes, the raw payload bytes followed by "\n". The header carries the
  # payload length and SHA-256. Payloads are not JSON-escaped, which keeps
  # the writer thread's CPU use (and so game-loop contention) low. Format 2
  # records (payload inside the JSON) are still read.
  class Journal
    FORMAT = 3

    Scan = Struct.new(:records, :corrupt_at, :torn_tail, keyword_init: true)

    attr_reader :path

    # create: false never creates the directory (read-only inspection).
    def initialize(path, fsync: true, create: true)
      @path = path
      @fsync = fsync
      FileUtils.mkdir_p(File.dirname(path), mode: 0o700) if create
    end

    def self.digest(data) = OpenSSL::Digest::SHA256.hexdigest(data.to_s)

    def append(records)
      buf = String.new(encoding: Encoding::BINARY)
      records.each do |r|
        data = r["data"]
        header = r.merge("v" => FORMAT)
        if data
          header.delete("data")
          header["len"] = data.bytesize
        end
        json = JSON.generate(header)
        buf << Zlib.crc32(json).to_s(16) << "\t" << json.b << "\n"
        buf << data.b << "\n" if data
      end
      File.open(@path, File::WRONLY | File::APPEND | File::CREAT, AtomicFile::MODE) do |f|
        before = f.size
        begin
          Faults.check!(:journal_append, path: @path)
          f.write(buf)
          f.flush
          f.fsync if @fsync
        rescue StandardError
          begin
            f.truncate(before)
            f.fsync if @fsync
          rescue SystemCallError, IOError
            nil
          end
          raise
        end
      end
    end

    def scan
      return Scan.new(records: [], corrupt_at: nil, torn_tail: false) unless File.exist?(@path)

      records = []
      raw = File.binread(@path)
      pos = 0
      n = 0
      while pos < raw.bytesize
        n += 1
        nl = raw.index("\n", pos)
        return Scan.new(records: records, corrupt_at: nil, torn_tail: true) unless nl

        record = parse_line(raw.byteslice(pos, nl - pos + 1))
        unless record
          # The last, newline-terminated record being bad is still a torn tail.
          torn = raw.index("\n", nl + 1).nil? && nl + 1 >= raw.bytesize
          return Scan.new(records: records, corrupt_at: torn ? nil : n, torn_tail: torn)
        end
        pos = nl + 1
        if (len = record.delete("len"))
          if pos + len + 1 > raw.bytesize
            return Scan.new(records: records, corrupt_at: nil, torn_tail: true)
          end
          unless raw.getbyte(pos + len) == 10
            return Scan.new(records: records, corrupt_at: n, torn_tail: false)
          end

          record["data"] = raw.byteslice(pos, len).force_encoding(Encoding::UTF_8)
          pos += len + 1
        end
        records << record
      end
      Scan.new(records: records, corrupt_at: nil, torn_tail: false)
    end

    def records = scan.records

    # Ops of transactions that committed but were never marked applied.
    # Returns [pending_tx_ops, problems] where problems lists human-readable
    # issues found (corruption, checksum mismatches).
    def pending_with_report
      result = scan
      problems = []
      problems << "corrupt record at line #{result.corrupt_at}" if result.corrupt_at
      txs = {}
      order = []
      result.records.each do |r|
        id = r["tx"]
        case r["op"]
        when "begin"
          txs[id] = { ops: [], committed: false, applied: false }
          order << id
        when "write", "delete" then txs[id] && txs[id][:ops] << r
        when "commit" then txs[id] && txs[id][:committed] = true
        when "applied" then txs[id] && txs[id][:applied] = true
        end
      end
      pending = []
      order.each do |id|
        t = txs[id]
        next unless t[:committed] && !t[:applied]

        bad = t[:ops].find { |op| op["op"] == "write" && op["sha"] && Journal.digest(op["data"]) != op["sha"] }
        if bad
          problems << "transaction #{id}: checksum mismatch for #{bad['path']}; transaction skipped"
          next
        end
        pending << t[:ops]
      end
      [pending, problems, result]
    end

    def pending = pending_with_report.first

    # Keeps a copy of a damaged journal before it is truncated.
    def quarantine!
      return nil unless File.exist?(@path)

      dest = File.join(File.dirname(@path), "corrupt-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(2)}.jsonl")
      FileUtils.cp(@path, dest)
      File.chmod(AtomicFile::MODE, dest)
      dest
    end

    def truncate! = AtomicFile.write(@path, "", fsync: @fsync, keep_previous: false)

    def size = File.exist?(@path) ? File.size(@path) : 0

    private

    def parse_line(line)
      crc, json = line.chomp.split("\t", 2)
      return nil unless json && Zlib.crc32(json).to_s(16) == crc

      JSON.parse(json.force_encoding(Encoding::UTF_8))
    rescue JSON::ParserError, EncodingError
      nil
    end
  end
end
