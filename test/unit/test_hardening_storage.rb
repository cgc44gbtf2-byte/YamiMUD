# frozen_string_literal: true

require_relative "../test_helper"

# Fault injection against the persistence layer: disk-full journal appends,
# failures between file writes, corrupt journals and data files, the async
# writer, schema migrations and file permissions.
class TestHardeningStorage < Minitest::Test
  include YamiMUD

  def setup
    @dir = tmpdir
    @store = Store.new(@dir, fsync: true)
  end

  def teardown
    Faults.clear!
    super
  end

  def test_disk_full_journal_append_changes_nothing_and_leaves_journal_clean
    @store.write_json("a/one.json", { "v" => 1 })
    size = @store.journal.size
    Faults.inject(:journal_append) { raise Errno::ENOSPC }
    assert_raises(StorageError) { @store.write_json("a/one.json", { "v" => 2 }) }
    assert_equal({ "v" => 1 }, @store.read_json("a/one.json"))
    assert_equal size, @store.journal.size, "partial record truncated away"
    assert @store.degraded?
    Faults.clear!
    @store.write_json("a/one.json", { "v" => 3 })
    refute @store.degraded?
    assert_equal({ "v" => 3 }, @store.read_json("a/one.json"))
    assert_empty Store.new(@dir).journal.pending_with_report[1], "journal has no corruption"
  end

  def test_failure_between_file_writes_is_completed_by_recovery
    calls = 0
    Faults.inject(:apply_op) do |path:|
      calls += 1
      raise Errno::EIO, path if calls == 2
    end
    assert_raises(StorageError) do
      @store.transaction do |tx|
        tx.write_json("p/alice.json", { "has" => "sword" })
        tx.write_json("w/room.json", { "floor" => [] })
      end
    end
    Faults.clear!
    assert_equal({ "has" => "sword" }, @store.read_json("p/alice.json"))
    assert_nil @store.read_json("w/room.json"), "second file not yet written: transaction half applied"
    # A new process (crash) replays the committed transaction from the journal.
    assert_equal 1, Store.new(@dir).recover!
    assert_equal({ "floor" => [] }, @store.read_json("w/room.json"))
  end

  def test_next_commit_also_completes_an_interrupted_one
    Faults.inject(:apply_op, times: 1) { raise Errno::EIO }
    assert_raises(StorageError) { @store.write_json("x/a.json", { "a" => 1 }) }
    @store.write_json("x/b.json", { "b" => 1 })
    assert_equal({ "a" => 1 }, @store.read_json("x/a.json"))
  end

  def test_mid_journal_corruption_is_quarantined_and_prefix_trusted
    j = @store.journal
    j.append([{ "op" => "begin", "tx" => "t1" },
              { "op" => "write", "tx" => "t1", "path" => "c/one.json", "data" => "{\"n\":1}\n",
                "sha" => Journal.digest("{\"n\":1}\n") },
              { "op" => "commit", "tx" => "t1" }])
    File.open(j.path, "a") { |f| f.write("garbage line\n") }
    j.append([{ "op" => "begin", "tx" => "t2" },
              { "op" => "write", "tx" => "t2", "path" => "c/two.json", "data" => "{}\n" },
              { "op" => "commit", "tx" => "t2" }])
    replayed = Store.new(@dir).recover!
    assert_equal 1, replayed
    assert @store.exist?("c/one.json")
    refute @store.exist?("c/two.json"), "nothing after corruption is trusted"
    assert_equal 1, Dir.glob(File.join(@dir, "journal", "corrupt-*.jsonl")).size
  end

  def test_payload_checksum_mismatch_skips_transaction
    @store.journal.append([{ "op" => "begin", "tx" => "t" },
                           { "op" => "write", "tx" => "t", "path" => "c/x.json", "data" => "{}\n", "sha" => "0" * 64 },
                           { "op" => "commit", "tx" => "t" }])
    s = Store.new(@dir)
    assert_equal 0, s.recover!
    refute s.exist?("c/x.json")
    assert_match(/checksum mismatch/, s.recover_report[:problems].join)
  end

  def test_corrupt_data_file_falls_back_to_previous_version
    @store.write_json("p/bob.json", { "v" => 1 })
    @store.write_json("p/bob.json", { "v" => 2 })
    File.write(File.join(@dir, "p", "bob.json"), "{\"v\": 2, trunc")
    assert_equal({ "v" => 1 }, @store.read_json("p/bob.json"))
    File.write(AtomicFile.previous_path(File.join(@dir, "p", "bob.json")), "also bad")
    assert_raises(StorageError) { @store.read_json("p/bob.json") }
  end

  def test_files_and_directories_are_private
    @store.write_json("accounts/a.json", { "x" => 1 })
    assert_equal 0o600, File.stat(File.join(@dir, "accounts", "a.json")).mode & 0o777
    assert_equal 0o600, File.stat(@store.journal.path).mode & 0o777
  end

  def test_async_writer_orders_writes_and_reads_your_writes
    completions = Completions.new
    writer = Writer.new(completions: completions).start
    @store.writer = writer
    results = []
    gate = Queue.new
    writer.enqueue(label: "hold") { gate.pop } # stall the writer
    @store.transaction_async(label: "w1", callback: ->(e) { results << [:w1, e] }) { |tx| tx.write_json("q/a.json", { "n" => 1 }) }
    @store.transaction_async(label: "w2", callback: ->(e) { results << [:w2, e] }) { |tx| tx.write_json("q/a.json", { "n" => 2 }) }
    assert_equal({ "n" => 2 }, @store.read_json("q/a.json"), "queued write visible before it hits disk")
    refute File.exist?(File.join(@dir, "q", "a.json"))
    assert_includes @store.list("q"), "q/a.json"
    gate << :go
    writer.flush
    completions.drain
    assert_equal [[:w1, nil], [:w2, nil]], results
    assert_equal({ "n" => 2 }, JSON.parse(File.read(File.join(@dir, "q", "a.json"))))
  ensure
    writer&.stop
  end

  def test_async_failure_reports_error_and_pending_read_reverts
    completions = Completions.new
    writer = Writer.new(completions: completions).start
    @store.writer = writer
    @store.write_json("q/b.json", { "n" => 1 }) # sync, before the fault
    Faults.inject(:journal_append) { raise Errno::ENOSPC }
    error = :unset
    @store.transaction_async(label: "w", callback: ->(e) { error = e }) { |tx| tx.write_json("q/b.json", { "n" => 9 }) }
    writer.flush
    completions.drain
    assert_kind_of StorageError, error
    assert_equal({ "n" => 1 }, @store.read_json("q/b.json"))
  ensure
    writer&.stop
  end

  def test_migration_from_schema_1
    legacy = { "format" => 1, "rooms" => { "town:sq" => [{ "kind" => "item", "id" => "i-1", "name" => "a coin" }],
                                            "keep:hall" => [{ "kind" => "item", "id" => "i-2", "name" => "a cup" }] } }
    @store.write_json("world/state.json", legacy)
    @store.write_json("world/areas/town.json", { "key" => "town", "name" => "Town" })
    backups = BackupManager.new(data_dir: @dir, backup_dir: File.join(tmpdir, "b"))
    m = Migrator.new(@store, backups: backups)
    assert_equal 1, m.schema
    assert_equal (1...Migrator::CURRENT).to_a, m.migrate!
    assert_equal Migrator::CURRENT, m.schema
    assert_equal [], @store.read_json("world/geography.json")["zones"], "3 -> 4 adds an empty geography"
    refute @store.exist?("world/state.json")
    assert_equal "a coin", @store.read_json("world/state/town.json")["rooms"]["town:sq"].first["name"]
    assert_equal "keep", @store.read_json("world/state/keep.json")["area"]
    assert(backups.list.any? { |n| n.include?("pre-migration-v1") })
    assert_empty m.migrate!, "idempotent"
  end

  def test_fresh_directory_and_future_schema
    m = Migrator.new(@store)
    assert_empty m.migrate!
    assert_equal Migrator::CURRENT, @store.read_json("meta.json")["schema"]
    @store.write_json("meta.json", { "schema" => Migrator::CURRENT + 1 })
    assert_raises(StorageError) { Migrator.new(@store).migrate! }
  end
end
