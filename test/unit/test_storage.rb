# frozen_string_literal: true

require_relative "../test_helper"

class TestStorage < Minitest::Test
  def setup
    @dir = tmpdir
    @store = YamiMUD::Store.new(@dir, fsync: true)
  end

  def test_atomic_write_leaves_no_temp_files
    YamiMUD::AtomicFile.write(File.join(@dir, "a", "b.txt"), "hello")
    assert_equal "hello", File.read(File.join(@dir, "a", "b.txt"))
    assert_empty Dir.glob(File.join(@dir, "a", ".*tmp"))
  end

  def test_transaction_writes_and_deletes
    @store.transaction do |tx|
      tx.write_json("players/bob.json", { "name" => "Bob" })
      tx.write_json("players/amy.json", { "name" => "Amy" })
    end
    assert_equal({ "name" => "Bob" }, @store.read_json("players/bob.json"))
    assert_equal %w[players/amy.json players/bob.json], @store.list("players")
    @store.delete("players/bob.json")
    refute @store.exist?("players/bob.json")
  end

  def test_failed_serialisation_writes_nothing
    assert_raises(JSON::GeneratorError) do
      @store.transaction do |tx|
        tx.write_json("x/a.json", { "ok" => 1 })
        tx.write_json("x/b.json", { "bad" => "\xFF".b.force_encoding("UTF-8") })
      end
    end
    refute @store.exist?("x/a.json")
  end

  def test_rejects_path_traversal
    %w[../etc/passwd /abs a/../../b a//b].each do |bad|
      assert_raises(YamiMUD::StorageError, bad) { @store.resolve(bad) }
    end
  end

  def test_corrupt_json_raises_storage_error
    FileUtils.mkdir_p(File.join(@dir, "p"))
    File.write(File.join(@dir, "p", "x.json"), "{not json")
    assert_raises(YamiMUD::StorageError) { @store.read_json("p/x.json") }
  end

  def test_recovery_replays_committed_and_discards_uncommitted
    j = @store.journal
    j.append([{ "op" => "begin", "tx" => "t1" },
              { "op" => "write", "tx" => "t1", "path" => "w/one.json", "data" => "{\"n\":1}\n" },
              { "op" => "commit", "tx" => "t1" }])
    j.append([{ "op" => "begin", "tx" => "t2" },
              { "op" => "write", "tx" => "t2", "path" => "w/two.json", "data" => "{\"n\":2}\n" }])
    replayed = YamiMUD::Store.new(@dir).recover!
    assert_equal 1, replayed
    assert_equal({ "n" => 1 }, @store.read_json("w/one.json"))
    refute @store.exist?("w/two.json")
    assert_equal 0, j.size
  end

  def test_torn_journal_tail_is_ignored
    j = @store.journal
    j.append([{ "op" => "begin", "tx" => "t1" },
              { "op" => "write", "tx" => "t1", "path" => "w/a.json", "data" => "{}\n" },
              { "op" => "commit", "tx" => "t1" }])
    File.open(j.path, "a") { |f| f.write("deadbeef\t{\"op\":\"begin\",\"tx\":\"t9\"") } # no newline
    assert_equal 1, j.pending.size

    File.open(j.path, "a") { |f| f.write("\n00000000\t{\"op\":\"commit\",\"tx\":\"t9\"}\n") }
    assert_equal 1, j.pending.size, "bad checksum must stop parsing"
  end

  def test_applied_transactions_are_not_replayed
    @store.write_json("w/a.json", { "v" => 1 })
    File.write(File.join(@dir, "w", "a.json"), "{\"v\":2}")
    YamiMUD::Store.new(@dir).recover!
    assert_equal({ "v" => 2 }, @store.read_json("w/a.json"))
  end
end

class TestBackups < Minitest::Test
  def test_snapshot_prune_and_restore
    root = tmpdir
    data = File.join(root, "data")
    FileUtils.mkdir_p(File.join(data, "players"))
    File.write(File.join(data, "players", "a.json"), '{"id":"c-a","snapshot":1}') # (1.0.0: restores are checked; a player is an object)
    File.write(File.join(data, ".running"), "x")
    File.write(File.join(data, "yamimud.lock"), "")
    mgr = YamiMUD::BackupManager.new(data_dir: data, backup_dir: File.join(root, "backups"), retention: 2)

    first = mgr.snapshot!("one")
    assert File.exist?(File.join(first, "players", "a.json"))
    refute File.exist?(File.join(first, ".running"))
    refute File.exist?(File.join(first, "yamimud.lock"))
    sleep 0.005
    mgr.snapshot!("two")
    sleep 0.005
    mgr.snapshot!("three")
    assert_equal 2, mgr.list.size
    refute_includes mgr.list, File.basename(first)

    File.write(File.join(data, "players", "a.json"), "changed")
    aside = mgr.restore!(mgr.list.first)
    assert_equal '{"id":"c-a","snapshot":1}', File.read(File.join(data, "players", "a.json"))
    assert File.directory?(aside)
  end

  def test_backup_dir_inside_data_dir_rejected
    root = tmpdir
    assert_raises(YamiMUD::ConfigError) do
      YamiMUD::BackupManager.new(data_dir: root, backup_dir: File.join(root, "b"))
    end
  end
end
