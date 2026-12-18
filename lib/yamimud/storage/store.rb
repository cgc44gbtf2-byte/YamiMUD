# frozen_string_literal: true

module YamiMUD
  # Flat-file JSON store rooted at the data directory.
  #
  # All writes go through transactions: payloads are serialised first (on the
  # caller's thread, so they capture a consistent moment), the whole
  # transaction is journalled with per-payload SHA-256 and fsynced, then each
  # file is replaced atomically. A crash at any point leaves either the old
  # state or (after journal replay on the next boot) the complete new state.
  #
  # Transactions can run synchronously (`transaction`) or on the background
  # writer thread (`transaction_async`). Queued writes are visible to
  # `read_json` immediately ("read your writes") so a character who quits
  # and logs straight back in never sees a stale file.
  class Store
    JOURNAL_CHECKPOINT_BYTES = 1_048_576

    attr_reader :root, :journal, :last_error, :metrics
    attr_accessor :writer

    include FallbackJournal

    # read_only (1.0.10): inspection only (expansion previews). Nothing is
    # created or written, nothing is replayed: no universe record, no
    # journal directory, no recovery; every commit raises. What recovery
    # would do is reported by recovery_needed.
    def initialize(root, fsync: true, pretty: false, metrics: nil, fallback_dir: nil, legacy_fallback_dirs: [], read_only: false)
      @root = File.expand_path(root)
      @fsync = fsync
      @pretty = pretty
      @read_only = read_only
      @metrics = metrics || Metrics.new
      FileUtils.mkdir_p(@root, mode: 0o700) unless read_only
      @journal = Journal.new(File.join(@root, "journal", "wal.jsonl"), fsync: fsync, create: !read_only)
      @tx_seq = 0
      @needs_recovery = false
      @mutex = Mutex.new
      @commit_lock = Mutex.new # (held for a whole commit; deployment snapshots hold it, reads never take it)
      @pending = {}         # rel path => [version, data or :deleted]
      @pending_version = 0
      @last_error = nil
      @writer = nil
      setup_fallback(fallback_dir, legacy_fallback_dirs)
    end

    def fsync? = @fsync

    def read_only? = @read_only

    # (read-only stores) What a writable open would have to do before the
    # data is current: {primary: n, fallback: n, blocked: message or nil}.
    def recovery_needed
      own = @fallback_survey.select { |e| e[:status] == :own && e[:current] }.sum { |e| e[:pending] }
      { primary: @journal.pending.size, fallback: own, blocked: @fallback_blocked }
    end

    def degraded? = !@last_error.nil? || @fallback_active

    def encode(obj)
      "#{@pretty ? JSON.pretty_generate(obj) : JSON.generate(obj)}\n"
    end

    # Maps a relative storage path to an absolute one, refusing anything that
    # could escape the data directory.
    def resolve(rel)
      rel = rel.to_s
      parts = rel.split(%r{[/\\]})
      if rel.empty? || rel.start_with?("/") || rel.include?("\0") || parts.any? { |p| p.empty? || p == ".." || p == "." }
        raise StorageError, "invalid storage path #{rel.inspect}"
      end

      File.join(@root, rel)
    end

    def exist?(rel)
      pending = @mutex.synchronize { @pending[rel] || @overlay[rel] }
      return pending[1] != :deleted if pending

      File.file?(resolve(rel))
    end

    # Reads a JSON document. A corrupt file falls back to its previous
    # version (kept by AtomicFile); only if both are unreadable is a
    # StorageError raised.
    def read_json(rel)
      pending = @mutex.synchronize { @pending[rel] || @overlay[rel] }
      if pending
        return nil if pending[1] == :deleted

        return JSON.parse(pending[1], max_nesting: 64)
      end
      path = resolve(rel)
      return nil unless File.file?(path)

      parse_file(path, rel)
    end

    def list(dir, ext: ".json")
      path = resolve(dir)
      names = File.directory?(path) ? Dir.children(path).select { |f| f.end_with?(ext) && !f.start_with?(".") } : []
      prefix = "#{dir}/"
      @mutex.synchronize do
        @overlay.merge(@pending).each do |rel, (_, data)|
          next unless rel.start_with?(prefix) && rel.end_with?(ext) && !rel.delete_prefix(prefix).include?("/")

          name = rel.delete_prefix(prefix)
          data == :deleted ? names.delete(name) : (names << name unless names.include?(name))
        end
      end
      names.sort.map { |f| "#{dir}/#{f}" }
    end

    def transaction
      tx = Transaction.new(self)
      yield tx
      commit(tx.ops)
    end

    # Serialises now (the block fills the transaction), writes on the
    # writer thread (or inline without one). `callback` receives nil on
    # success or the exception on failure, on the game-loop thread.
    def transaction_async(label: "transaction", callback: nil)
      tx = Transaction.new(self)
      yield tx
      submit(tx.ops, label: label, &callback)
    end

    def submit(ops, label: "transaction", &callback)
      if @writer.nil? || ops.empty?
        error = begin
          commit(ops)
          nil
        rescue StorageError, SystemCallError, IOError => e
          e
        end
        callback&.call(error)
        return
      end
      version = stage_pending(ops)
      @writer.enqueue(label: label, callback: callback, cleanup: -> { unstage_pending(ops, version) }) do
        commit(ops)
      end
    end

    def write_json(rel, obj) = transaction { |tx| tx.write_json(rel, obj) }

    # Runs the block while no commit can be applied (deployment snapshots:
    # a consistent cut of the files). Refused while the fallback journal
    # holds transactions the primary files don't have yet.
    # Only commits wait meanwhile (the commit lock); reads and the
    # read-your-writes overlay don't.
    def quiesced
      @commit_lock.synchronize do
        raise StorageError, "storage is degraded (fallback journal in use); no consistent snapshot possible" if @fallback_active

        yield
      end
    end

    def delete(rel) = transaction { |tx| tx.delete(rel) }

    # Replays committed-but-unapplied transactions (primary journal, then
    # the fallback journal into the primary). Returns how many.
    def recover!
      raise StorageError, "storage opened read-only: recovery is not run here" if @read_only

      @mutex.synchronize do
        n = recover_locked
        raise StorageError, @fallback_blocked if @fallback_blocked

        if @fallback
          pending = @fallback.pending
          unless pending.empty?
            pending.each { |ops| stage_overlay(ops) }
            @fallback_active = true
            Log.warn("fallback journal holds #{pending.size} transaction(s); replaying into primary storage")
            n += pending.size if drain_fallback_locked
          end
        end
        n
      end
    end

    def recover_report = @last_recovery

    # Synchronous commit (the writer thread calls this too). Uses the
    # fallback journal when the primary fails; raises only if both fail.
    def commit(ops)
      return 0 if ops.empty?
      raise StorageError, "storage opened read-only: nothing can be written" if @read_only

      @commit_lock.synchronize { commit_unlocked(ops) }
    end

    def commit_unlocked(ops)
      @mutex.synchronize do
        # While the fallback holds unreplayed transactions, keep writing there
        # so that order is preserved, unless the primary has recovered.
        return fallback_commit_locked(ops) if @fallback_active && !drain_fallback_locked

        begin
          primary_commit_locked(ops)
        rescue StorageError => e
          raise unless @fallback

          Log.error("primary storage failed (#{e.message}); using fallback journal #{@fallback.path}")
          fallback_commit_locked(ops)
        end
      end
    end

    private

    def primary_commit_locked(ops)
      begin
        recover_locked if @needs_recovery
        id = "#{Process.pid}-#{Time.now.to_i}-#{@tx_seq += 1}"
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        journalled = ops.map { |o| o["op"] == "write" ? o.merge("tx" => id, "sha" => Journal.digest(o["data"])) : o.merge("tx" => id) }
        begin
          @journal.append([{ "op" => "begin", "tx" => id, "at" => Time.now.utc.iso8601 }, *journalled,
                           { "op" => "commit", "tx" => id }])
        rescue StandardError => e
          fail_with(StorageError.new("journal write failed: #{e.message}"))
        end
        @needs_recovery = true
        apply(ops)
        begin
          @journal.append([{ "op" => "applied", "tx" => id }])
          @needs_recovery = false
          @journal.truncate! if @journal.size > JOURNAL_CHECKPOINT_BYTES
        rescue StandardError => e
          # Files are written; the next commit or boot re-applies idempotently.
          Log.warn("journal 'applied' marker failed (#{e.message}); will be reconciled")
        end
        @last_error = nil
        @metrics.observe("storage.commit_ms", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
        @metrics.increment("storage.commits")
        @metrics.increment("storage.bytes_written", ops.sum { |o| o["data"].to_s.bytesize })
        ops.size
      end
    end

    def recover_locked
      pending, problems, scan = @journal.pending_with_report
      unless problems.empty?
        copy = @journal.quarantine!
        problems.each { |p| Log.error("journal: #{p}") }
        Log.error("journal: damaged journal preserved as #{copy}") if copy
        @metrics.increment("storage.journal_corruption")
      end
      Log.warn("journal: ignoring torn final record (interrupted write)") if scan.torn_tail
      pending.each { |ops| apply(ops) }
      @journal.truncate!
      @needs_recovery = false
      @last_recovery = { replayed: pending.size, problems: problems, torn_tail: scan.torn_tail }
      pending.size
    end

    def apply(ops)
      ops.each do |op|
        Faults.check!(:apply_op, path: op["path"])
        path = resolve(op["path"])
        case op["op"]
        when "write" then AtomicFile.write(path, op["data"], fsync: @fsync)
        when "delete" then FileUtils.rm_f(path)
        end
      end
    rescue SystemCallError, IOError => e
      fail_with(StorageError.new("failed applying transaction: #{e.message}"))
    end

    def fail_with(error)
      @last_error = error
      @metrics.increment("storage.failures")
      raise error
    end

    def parse_file(path, rel)
      JSON.parse(File.read(path, encoding: "UTF-8"), max_nesting: 64)
    rescue JSON::ParserError, EncodingError => e
      prev = AtomicFile.previous_path(path)
      if File.file?(prev)
        begin
          doc = JSON.parse(File.read(prev, encoding: "UTF-8"), max_nesting: 64)
          Log.error("#{rel} is corrupt (#{e.message[0, 80]}); using its previous version")
          @metrics.increment("storage.corrupt_files_recovered")
          return doc
        rescue JSON::ParserError, EncodingError
          nil
        end
      end
      raise StorageError, "corrupt JSON in #{rel}: #{e.message}"
    end

    def stage_pending(ops)
      @mutex.synchronize do
        version = (@pending_version += 1)
        ops.each { |o| @pending[o["path"]] = [version, o["op"] == "write" ? o["data"] : :deleted] }
        version
      end
    end

    def unstage_pending(ops, version)
      @mutex.synchronize do
        ops.each { |o| @pending.delete(o["path"]) if @pending[o["path"]]&.first == version }
      end
    end
  end
end
