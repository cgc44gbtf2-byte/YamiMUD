# frozen_string_literal: true

require_relative "support"

# Fallback journal isolation between universes (1.0.9) and universe
# identity (1.0.10). Two configurations (here "data_a" and "data_b", as the
# default world and Ashen Dominion) share one fallback location; each has a
# dedicated journal directory named after its complete universe id, and
# nothing is ever replayed into another universe. Pending transactions whose
# owner can't be confirmed block the boot until an administrator decides;
# nothing is discarded.
class TestFallbackIsolation < Minitest::Test
  include IntegrationHelpers

  J = YamiMUD::Store::FallbackJournal

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    YamiMUD::Faults.clear!
    super
  end

  def shared = File.join(@root, "shared-fallback")

  def universe(data, extra = {}, fallback: shared)
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
                                 "storage" => { "data_dir" => data, "backup_dir" => "#{data}-backups", "fallback_dir" => fallback } },
                               extra)
  end

  def player_file(data, name)
    path = File.join(@root, data, "players", "#{name}.json")
    File.exist?(path) ? JSON.parse(File.read(path)) : {}
  end

  def fail_primary!
    YamiMUD::Faults.inject(:journal_append) { |path:| raise Errno::EIO, "primary disk" unless path.include?("fallback") }
  end

  # Leaves universe `data` down with a change only its fallback journal holds.
  def strand(data, account, char, fallback: shared)
    start_engine(@root, universe(data, fallback: fallback))
    a = new_player(account, char)
    a.cmd("e", "Walled Garden")
    fail_primary!
    a.cmd("get lantern", "You get a brass lantern.")
    stop_engine
    YamiMUD::Faults.clear!
    @clients&.each(&:close)
    @clients = []
    assert_empty Array(player_file(data, char.downcase)["contents"]), "only the fallback holds it"
  end

  def lanterns(data, char) = Array(player_file(data, char)["contents"]).map { |i| i["name"] }

  def cli(config_hash, *args)
    path = File.join(@root, "cli-#{SecureRandom.hex(3)}.yml")
    File.write(path, YAML.dump(YamiMUD::Config.deep_merge(config_hash, "logging" => { "stdout" => false, "file" => "log/cli.log" })))
    IO.popen([RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--root", @root, "--config", path, *args],
             err: %i[child out], &:read)
  end

  def uid(data) = JSON.parse(File.read(File.join(@root, data, J::UNIVERSE_FILE)))["id"]
  def own_dir(data, fallback: shared) = File.join(fallback, "u-#{uid(data)}")

  def legacy_journal(dir, rel, data, tags = {})
    FileUtils.mkdir_p(dir)
    j = YamiMUD::Journal.new(File.join(dir, J::JOURNAL_FILE), fsync: false)
    j.append([{ "op" => "begin", "tx" => "old-1" }.merge(tags),
              { "op" => "write", "tx" => "old-1", "path" => rel, "data" => data, "sha" => YamiMUD::Journal.digest(data) }.merge(tags),
              { "op" => "commit", "tx" => "old-1" }])
    j
  end

  def digest_of(file) = OpenSSL::Digest::SHA256.file(file).hexdigest[0, 16]

  # Every file under these directories with its content (to prove nothing changed).
  def contents(*dirs)
    dirs.flat_map { |d| Dir.glob("#{d}/**/*", File::FNM_DOTMATCH).select { |f| File.file?(f) } }.sort.to_h { |f| [f, File.binread(f)] }
  end

  # Each universe journals in its own directory; one universe's pending
  # recovery is never replayed into the other, and each recovers its own.
  def test_two_universes_recover_independently
    strand("data_a", "Alice", "Aria")
    strand("data_b", "Bob", "Bria")
    dirs = Dir[File.join(shared, "*")].select { |d| File.directory?(d) }.map { |d| File.basename(d) }.sort
    assert_equal ["u-#{uid('data_a')}", "u-#{uid('data_b')}"].sort, dirs, "a journal directory each, named by the complete id"
    assert_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/, uid("data_a"))
    refute File.exist?(File.join(shared, J::JOURNAL_FILE)), "nothing journalled in the shared root"
    start_engine(@root, universe("data_b"))
    assert_equal ["a brass lantern"], lanterns("data_b", "bria")
    refute File.exist?(File.join(@root, "data_b", "players", "aria.json")), "A's player never written into B"
    assert_empty lanterns("data_a", "aria"), "A untouched while B recovers"
    stop_engine
    start_engine(@root, universe("data_a"))
    assert_equal ["a brass lantern"], lanterns("data_a", "aria")
    refute File.exist?(File.join(@root, "data_a", "players", "bria.json"))
    owner = JSON.parse(File.read(File.join(own_dir("data_a"), J::OWNER_FILE)))
    assert_equal File.join(@root, "data_a"), owner["data_dir"]
    assert_equal uid("data_a"), owner["universe"]
    assert J.sealed?(owner), "the owner record carries its checksum"
    assert J.sealed?(JSON.parse(File.read(File.join(@root, "data_a", J::UNIVERSE_FILE))))
  end

  # A journal written before 1.0.9 (no owner) with pending transactions
  # blocks every universe that might own it; nothing is replayed or deleted
  # until an administrator adopts it into one of them, confirming exactly
  # what was inspected. The adoption is recorded, and can't be repeated.
  def test_unowned_pending_transactions_need_an_administrator
    start_engine(@root, universe("data_a"))
    stop_engine
    start_engine(@root, universe("data_b"))
    stop_engine
    data = JSON.generate("name" => "Cora", "contents" => [{ "name" => "an old coin" }])
    legacy_journal(shared, "players/cora.json", data)
    file = File.join(shared, J::JOURNAL_FILE)
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    assert_match(/can't be confirmed as this one/, err.message)
    assert_match(/written before 1\.0\.9/, err.message)
    assert_match(/--adopt-fallback/, err.message)
    assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_b")) }
    refute File.exist?(File.join(@root, "data_a", "players", "cora.json"))
    refute File.exist?(File.join(@root, "data_b", "players", "cora.json"))
    assert File.exist?(file), "kept"
    # status (read-only) shows it, with the digest to confirm
    before = contents(shared, File.join(@root, "data_a"))
    out = cli(universe("data_a"), "--fallback-status")
    assert_match(/legacy .*1 pending transaction.*BLOCKS START/, out)
    assert_match(%r{write players/cora\.json}, out)
    assert_includes out, "digest #{digest_of(file)}"
    assert_equal before, contents(shared, File.join(@root, "data_a")), "status changes nothing"
    # adoption needs the confirmation
    out = cli(universe("data_b"), "--adopt-fallback", file)
    assert_match(/confirmation needed.*--confirm #{digest_of(file)}/m, out)
    assert File.exist?(file)
    out = cli(universe("data_b"), "--adopt-fallback", file, "--confirm", "0123456789abcdef")
    assert_match(/confirmation needed/, out, "a wrong digest is refused")
    out = cli(universe("data_b"), "--adopt-fallback", file, "--confirm", digest_of(file))
    assert_match(/Adopted 1 transaction/, out)
    refute File.exist?(file)
    kept = Dir[File.join(shared, "#{J::JOURNAL_FILE}.adopted-*-by-#{uid('data_b')}")]
    assert_equal 1, kept.size, "the source is kept, renamed"
    ledger = J.ledger_entries(own_dir("data_b"))
    assert_equal %w[started done], ledger.map { |l| l["state"] }, "the adoption is recorded before and after"
    assert_equal file, ledger.first["source"]
    assert ledger.first["by"]
    # the same journal can't be adopted twice (by B again, or by A)
    FileUtils.cp(kept.first, file)
    out = cli(universe("data_b"), "--adopt-fallback", file, "--confirm", digest_of(file))
    assert_match(/already adopted/, out)
    out = cli(universe("data_b"), "--set-aside-fallback", file)
    assert_match(/Set aside as/, out)
    refute File.exist?(file)
    assert_equal 1, Dir["#{file}.set-aside-*"].size
    assert_equal "set_aside", J.ledger_entries(own_dir("data_b")).last["state"]
    start_engine(@root, universe("data_b"))
    assert_equal "an old coin", player_file("data_b", "cora")["contents"].first["name"]
    stop_engine
    start_engine(@root, universe("data_a"))
    refute File.exist?(File.join(@root, "data_a", "players", "cora.json")), "never into A"
  end

  # A universe that once shared the default world's fallback location
  # (Ashen Dominion before 1.0.9) names it in storage.legacy_fallback_dirs
  # and is blocked by unowned pending data there too.
  def test_a_legacy_location_is_checked
    old = File.join(@root, "data-fallback")
    legacy_journal(old, "players/dana.json", JSON.generate("name" => "Dana"))
    cfg = universe("data_a", { "storage" => { "legacy_fallback_dirs" => [old] } })
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, cfg) }
    assert_includes err.message, File.join(old, J::JOURNAL_FILE)
    YamiMUD::Journal.new(File.join(old, J::JOURNAL_FILE), fsync: false).truncate!
    start_engine(@root, cfg)
    assert @engine
  end

  # Operations tagged with another universe are never replayed, even from
  # this universe's own journal directory; nor are untagged ones there.
  def test_foreign_operations_are_never_replayed
    start_engine(@root, universe("data_a"))
    stop_engine
    data = JSON.generate("name" => "Eve")
    other = SecureRandom.uuid
    legacy_journal(own_dir("data_a"), "players/eve.json", data, "universe" => other)
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    assert_match(/another universe or epoch/, err.message)
    refute File.exist?(File.join(@root, "data_a", "players", "eve.json"))
    # adopting them here is refused: they belong to the other universe
    file = File.join(own_dir("data_a"), J::JOURNAL_FILE)
    FileUtils.mkdir_p(File.join(shared, "elsewhere"))
    moved = File.join(shared, "elsewhere", J::JOURNAL_FILE)
    File.rename(file, moved)
    out = cli(universe("data_a"), "--adopt-fallback", moved, "--confirm", digest_of(moved))
    assert_match(/belong to another universe \(#{other}\)/, out)
    assert File.exist?(moved)
  end

  # A renamed data directory (1.0.9 named journals after the data
  # directory and lost them) keeps its journal: the name is the id's.
  def test_a_renamed_data_directory_keeps_its_recovery
    strand("data_a", "Alice", "Aria")
    File.rename(File.join(@root, "data_a"), File.join(@root, "data_renamed"))
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_renamed")) }
    assert_match(/recorded for #{Regexp.escape(File.join(@root, 'data_a'))}/, err.message)
    assert_match(/--confirm-relocation/, err.message)
    out = cli(universe("data_renamed"), "--confirm-relocation")
    assert_match(/moved from .*data_a to .*data_renamed; 1 journal directory follow/, out)
    start_engine(@root, universe("data_renamed"))
    assert_equal ["a brass lantern"], lanterns("data_renamed", "aria"), "the pending change is replayed after the move"
    rec = JSON.parse(File.read(File.join(@root, "data_renamed", J::UNIVERSE_FILE)))
    assert_equal "moved", rec["history"].last["event"]
  end

  # A copy of a data directory whose original is still in place is a
  # clone: started, it becomes a universe of its own (new id, original
  # noted) and never takes the original's journal, which the original
  # still replays.
  def test_a_cloned_data_directory_becomes_its_own_universe
    strand("data_a", "Alice", "Aria")
    original = uid("data_a")
    FileUtils.cp_r(File.join(@root, "data_a"), File.join(@root, "data_copy"))
    out = cli(universe("data_copy"), "--fallback-status")
    assert_match(/is a copy of .*data_a/, out)
    start_engine(@root, universe("data_copy"))
    assert_empty lanterns("data_copy", "aria")
    rec = JSON.parse(File.read(File.join(@root, "data_copy", J::UNIVERSE_FILE)))
    refute_equal original, rec["id"]
    assert_equal original, rec.dig("cloned_from", "id")
    stop_engine
    assert_equal original, uid("data_a"), "the original keeps its identity"
    start_engine(@root, universe("data_a"))
    assert_equal ["a brass lantern"], lanterns("data_a", "aria")
  end

  # A moved data directory (the original place is gone): with nothing
  # pending the record simply follows it; with pending transactions an
  # administrator confirms the move (tested above). A move can't be
  # confirmed for a copy.
  def test_a_moved_data_directory
    start_engine(@root, universe("data_a"))
    stop_engine
    id = uid("data_a")
    File.rename(File.join(@root, "data_a"), File.join(@root, "data_new"))
    start_engine(@root, universe("data_new"))
    rec = JSON.parse(File.read(File.join(@root, "data_new", J::UNIVERSE_FILE)))
    assert_equal id, rec["id"], "the same universe"
    assert_equal File.join(@root, "data_new"), rec["data_dir"]
    assert_equal File.join(@root, "data_new"), JSON.parse(File.read(File.join(own_dir("data_new"), J::OWNER_FILE)))["data_dir"]
    stop_engine
    FileUtils.cp_r(File.join(@root, "data_new"), File.join(@root, "data_twin"))
    out = cli(universe("data_twin"), "--confirm-relocation")
    assert_match(/still holds this universe .*a copy, not a move/m, out)
  end

  # The fallback location changed in the configuration: pending
  # transactions at the previous location (from the universe record) are
  # found and wait for the administrator; adopting them (verified as this
  # universe's) replays them.
  def test_a_changed_fallback_location
    strand("data_a", "Alice", "Aria")
    other = File.join(@root, "new-fallback")
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a", fallback: other)) }
    assert_match(/previous fallback location/, err.message)
    file = File.join(own_dir("data_a"), J::JOURNAL_FILE)
    out = cli(universe("data_a", fallback: other), "--adopt-fallback", file, "--confirm", digest_of(file))
    assert_match(/Adopted \d+ transaction/, out)
    start_engine(@root, universe("data_a", fallback: other))
    assert_equal ["a brass lantern"], lanterns("data_a", "aria")
  end

  # A universe restored from a backup starts a new epoch: transactions
  # journalled before the restore are not replayed into the restored data
  # without an administrator.
  def test_a_restored_universe_does_not_replay_older_transactions
    start_engine(@root, universe("data_a"))
    stop_engine
    mgr = YamiMUD::BackupManager.new(data_dir: File.join(@root, "data_a"), backup_dir: File.join(@root, "data_a-backups"))
    name = File.basename(mgr.snapshot!("before"))
    strand("data_a", "Alice", "Aria")
    mgr.restore!(name)
    rec = JSON.parse(File.read(File.join(@root, "data_a", J::UNIVERSE_FILE)))
    assert_equal 1, rec["epoch"]
    assert_equal "restored", rec["history"].last["event"]
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    assert_match(/restored from a backup/, err.message)
    file = File.join(own_dir("data_a"), J::JOURNAL_FILE)
    out = cli(universe("data_a"), "--set-aside-fallback", file)
    assert_match(/Set aside/, out)
    start_engine(@root, universe("data_a"))
    refute File.exist?(File.join(@root, "data_a", "players", "aria.json")), "the restore stands"
  end

  # -- (1.0.11) recovery generations ------------------------------------------------------------

  def mgr(data = "data_a") = YamiMUD::BackupManager.new(data_dir: File.join(@root, data), backup_dir: File.join(@root, "#{data}-backups"))
  def record(data = "data_a") = JSON.parse(File.read(File.join(@root, data, J::UNIVERSE_FILE)))

  # The defect: 1.0.10 took the restored data's epoch from the backup, so
  # restoring the same backup twice gave both restorations the same epoch,
  # and fallback transactions journalled after the first restore matched the
  # second one and were replayed into it. Each restoration now has a unique
  # generation and a higher epoch; those transactions are stale, never
  # replayed, kept whole for the administrator.
  def test_restoring_the_same_backup_twice_never_repeats_a_recovery_identity
    start_engine(@root, universe("data_a"))
    stop_engine
    id = uid("data_a")
    name = File.basename(mgr.snapshot!("same"))
    mgr.restore!(name)
    first = record
    assert_equal id, first["id"], "the universe keeps its identity"
    assert_match(J::UUID, first["generation"])
    # between the restorations: a change only the fallback journal holds
    strand("data_a", "Alice", "Aria")
    journal = File.join(own_dir("data_a"), J::JOURNAL_FILE)
    tags = File.readlines(journal).reject { |l| l.strip.empty? }.map { |l| JSON.parse(l.split("\t", 2).last) }.select { |o| o["universe"] }.map { |o| o["generation"] }.uniq
    assert_equal [first["generation"]], tags, "journalled in the first restoration's generation"
    kept = contents(own_dir("data_a"))
    mgr.restore!(name)
    second = record
    assert_equal id, second["id"]
    refute_equal first["generation"], second["generation"], "a new generation"
    assert_operator second["epoch"], :>, first["epoch"], "and a higher epoch, though the backup is the same"
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    assert_match(/restored from a backup/, err.message)
    refute File.exist?(File.join(@root, "data_a", "players", "aria.json")), "the stale transaction was not replayed"
    assert_equal kept, contents(own_dir("data_a")), "the journal is kept as it was, for the administrator"
    assert_match(/BLOCKS START/, cli(universe("data_a"), "--fallback-status"))
  end

  # Different backups, one after the other: each restoration its own
  # generation, epochs only ever increasing (whatever the backups hold).
  def test_restoring_different_backups_only_moves_forward
    start_engine(@root, universe("data_a"))
    stop_engine
    older = File.basename(mgr.snapshot!("older"))
    sleep 0.01
    newer = File.basename(mgr.snapshot!("newer"))
    seen = []
    [newer, older, newer, older].each do |b|
      mgr.restore!(b)
      seen << record.values_at("epoch", "generation")
    end
    assert_equal seen.map(&:first).sort, seen.map(&:first), "epochs increase: #{seen.map(&:first)}"
    assert_equal seen.size, seen.map(&:first).uniq.size
    assert_equal seen.size, seen.map(&:last).uniq.size, "every generation unique"
    assert_equal %w[restored] * 4, record["history"].last(4).map { |h| h["event"] }
    # and an ordinary start after the last one runs (nothing pending)
    start_engine(@root, universe("data_a"))
    owner = JSON.parse(File.read(File.join(own_dir("data_a"), J::OWNER_FILE)))
    assert_equal record["generation"], owner["generation"], "the journal directory follows the current generation"
  end

  # A restoration interrupted between its two renames is undone; the live
  # data keeps its generation; the next restoration gets a generation of
  # its own, never the interrupted attempt's.
  def test_an_interrupted_restoration_leaves_the_live_generation
    start_engine(@root, universe("data_a"))
    stop_engine
    name = File.basename(mgr.snapshot!("cut"))
    m = mgr
    m.restore!(name)
    live = record
    attempted = nil
    m.swap_hook = lambda do
      attempted = JSON.parse(File.read(File.join(YamiMUD::BackupManager.staging_path(File.join(@root, "data_a")), J::UNIVERSE_FILE)))
      raise Interrupt
    end
    assert_raises(Interrupt, YamiMUD::StorageError) { m.restore!(name) }
    assert_equal live, record, "undone: the live data and its generation as they were"
    refute_equal live["generation"], attempted["generation"]
    m.swap_hook = nil
    m.restore!(name)
    now = record
    refute_includes [live["generation"], attempted["generation"]], now["generation"]
    assert_operator now["epoch"], :>, live["epoch"]
  end

  # A backup made before universe records existed (1.0.8 and earlier) is
  # restored into the universe it belongs to, with a new generation.
  def test_a_backup_from_an_earlier_version_keeps_the_universe
    start_engine(@root, universe("data_a"))
    stop_engine
    id = uid("data_a")
    name = File.basename(mgr.snapshot!("old"))
    File.delete(File.join(@root, "data_a-backups", name, J::UNIVERSE_FILE))
    mgr.restore!(name)
    assert_equal id, record["id"], "the live universe's identity"
    assert_match(J::UUID, record["generation"])
    start_engine(@root, universe("data_a"))
  end

  # Missing or invalid owner records, and damaged journals: blocked, kept
  # whole for inspection; a damaged journal is adopted only partially,
  # when the administrator says so.
  def test_missing_owner_and_damaged_journals_are_kept_for_the_administrator
    strand("data_a", "Alice", "Aria")
    dir = own_dir("data_a")
    File.write(File.join(dir, J::OWNER_FILE), JSON.generate("universe" => uid("data_a"), "data_dir" => "x", "check" => "forged"))
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    assert_match(/owner record is missing or invalid/, err.message)
    File.delete(File.join(dir, J::OWNER_FILE))
    assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    # damage: a corrupt record in the middle
    file = File.join(dir, J::JOURNAL_FILE)
    J.write_owner(dir, File.join(@root, "data_a"), JSON.parse(File.read(File.join(@root, "data_a", J::UNIVERSE_FILE))))
    raw = File.binread(file)
    File.binwrite(file, "#{raw}deadbeef\t{\"op\":\"nonsense\"}\n#{raw}")
    before = File.binread(file)
    err = assert_raises(YamiMUD::StorageError) { start_engine(@root, universe("data_a")) }
    assert_match(/damaged/, err.message)
    assert_equal before, File.binread(file), "kept exactly as it was"
    moved = File.join(@root, "inspect", J::JOURNAL_FILE)
    FileUtils.mkdir_p(File.dirname(moved))
    FileUtils.cp(file, moved)
    out = cli(universe("data_a"), "--adopt-fallback", moved, "--confirm", digest_of(moved))
    assert_match(/is damaged .*--partial/m, out)
  end

  # An adoption cut off after journalling (before the source was renamed)
  # is completed at the next start; one cut off before journalling is
  # abandoned with the source untouched. Neither duplicates anything.
  def test_an_interrupted_adoption_is_completed_or_abandoned
    start_engine(@root, universe("data_a"))
    stop_engine
    root = File.join(@root, "data_a")
    u = J.read_universe(root)
    file = legacy_journal(shared, "players/gus.json", JSON.generate("name" => "Gus", "contents" => [{ "name" => "a key" }])).path
    YamiMUD::Faults.inject(:adoption_rename) { |path:| raise Errno::EIO, "crash #{path}" }
    assert_raises(Errno::EIO) { J.adopt!(root, u, shared, file, confirm: digest_of(file), fsync: false) }
    YamiMUD::Faults.clear!
    assert File.exist?(file), "cut off before the rename"
    assert_equal "started", J.ledger_entries(own_dir("data_a")).last["state"]
    start_engine(@root, universe("data_a"))
    assert_equal "a key", player_file("data_a", "gus")["contents"].first["name"]
    stop_engine
    refute File.exist?(file), "completed: the source renamed"
    assert_equal %w[started done], J.ledger_entries(own_dir("data_a")).map { |l| l["state"] }
    # cut off before journalling: abandoned, source untouched
    file2 = legacy_journal(File.join(@root, "x"), "players/hal.json", JSON.generate("name" => "Hal")).path
    J.ledger_append(own_dir("data_a"), { "id" => "adopt-test", "state" => "started", "source" => file2, "kept" => "#{file2}.k",
                                          "transactions" => ["abc"], "source_sha256" => "x" })
    assert_equal [["adopt-test", :abandoned]], J.finish_adoptions!(root, J.read_universe(root), shared)
    assert File.exist?(file2)
  end

  # A 1.0.9 journal directory (data directory name and 8 characters) that
  # is verifiably this universe's takes the new name and is replayed.
  def test_a_1_0_9_journal_directory_is_taken_over
    strand("data_a", "Alice", "Aria")
    File.rename(own_dir("data_a"), File.join(shared, "data_a-#{uid('data_a')[0, 8]}"))
    start_engine(@root, universe("data_a"))
    assert_equal ["a brass lantern"], lanterns("data_a", "aria")
    assert File.directory?(own_dir("data_a"))
  end
end
