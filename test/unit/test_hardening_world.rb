# frozen_string_literal: true

require_relative "../test_helper"

# Ownership integrity: atomic transfers, consistent snapshots and duplicate
# suppression after crashes.
class TestHardeningWorld < Minitest::Test
  include YamiMUD

  def setup
    @dir = tmpdir
    @store = Store.new(@dir, fsync: false)
    @world = new_world
    @area = @world.create_area("town", "Town")
    @square = @world.create_room(@area, "square", "Town Square")
    @world.create_prototype(@area, "coin", "item", "name" => "a coin")
    @world.create_prototype(@area, "box", "item", "name" => "a box", "flags" => ["container"], "capacity" => 1)
    @alice = Character.new(id: "c-alice", name: "Alice", account_name: "a")
    @world.place_character(@alice, @square)
    @store.transaction { |tx| @world.write_snapshot(tx, full: true) }
  end

  def teardown
    Faults.clear!
    super
  end

  def new_world = World.new(store: @store, events: EventBus.new, scheduler: Scheduler.new)

  def reload
    w = new_world.load!
    char = PlayerStore.new(store: @store).load("Alice")
    w.place_character(char, w.room("town:square")) if char
    [w, char]
  end

  def all_items(world) = world.rooms.flat_map(&:items) + world.players.flat_map(&:items)

  def test_transfer_rolls_back_when_destination_breaks
    coin = @world.spawn("town:coin", into: @square)
    bad = Item.new(id: "i-bad", name: "a broken bag", flags: ["container"])
    def bad.add_entity(_e) = raise(IOError, "boom")
    @world.register(bad)
    bad.move_to(@square) rescue nil # rubocop:disable Style/RescueModifier
    @square.load_child(bad) unless bad.location
    assert_raises(IOError) { @world.transfer(coin, bad) }
    assert_equal @square, coin.location
    assert_includes @square.contents, coin
    assert_empty @world.integrity_report
  end

  def test_transfer_validates_capacity_without_side_effects
    box = @world.spawn("town:box", into: @square)
    a = @world.spawn("town:coin", into: box)
    b = @world.spawn("town:coin", into: @alice)
    assert_raises(ValidationError) { @world.transfer(b, box) }
    assert_equal @alice, b.location
    assert_equal [a], box.contents
  end

  def test_transfer_marks_both_owners_dirty_and_snapshot_clears_them
    coin = @world.spawn("town:coin", into: @square)
    @store.transaction { |tx| @world.write_snapshot(tx) }
    assert_empty @world.dirty_characters
    @world.transfer(coin, @alice)
    assert_equal [@alice], @world.dirty_characters
    assert_equal ["town"], @world.dirty_states
    seq_before = @world.snapshot_seq
    tx = Store::Transaction.new(@store)
    info = @world.write_snapshot(tx)
    assert_equal seq_before + 1, info.seq
    assert_equal %w[meta.json players/alice.json world/state/town.json], tx.ops.map { |o| o["path"] }.sort
    assert_empty @world.dirty_characters
    @world.remark_dirty(info) # as if the write failed
    assert_equal [@alice], @world.dirty_characters
  end

  def test_crash_between_snapshot_files_never_duplicates_or_loses
    coin = @world.spawn("town:coin", into: @square)
    @store.transaction { |tx| @world.write_snapshot(tx) }
    @world.transfer(coin, @alice)
    # Crash after the player file was written but before the area state.
    written = 0
    Faults.inject(:apply_op) do |path:|
      written += 1
      raise Errno::EIO, "crash" if path.start_with?("world/state/")
    end
    assert_raises(StorageError) { @store.transaction { |tx| @world.write_snapshot(tx) } }
    Faults.clear!
    # Without recovery the disk holds two copies (player file new, area old)...
    w_dirty, = reload
    assert_operator w_dirty.duplicates_suppressed, :>=, 1, "duplicate detected and suppressed, not re-numbered"
    assert_equal 1, all_items(w_dirty).count { |i| i.id == coin.id }
    # ...and once the journal is replayed the snapshot is complete and clean.
    Store.new(@dir).recover!
    w, char = reload
    assert_equal 0, w.duplicates_suppressed
    assert_equal [coin.id], char.items.map(&:id)
    assert_empty w.room("town:square").items
  end

  def test_newest_snapshot_wins_on_duplicate
    coin = @world.spawn("town:coin", into: @square)
    @store.transaction { |tx| @world.write_snapshot(tx, full: true) }
    old_area = @store.read_json("world/state/town.json")
    @world.transfer(coin, @alice)
    @store.transaction { |tx| @world.write_snapshot(tx) }
    # Simulate a stale area file (e.g. restored by hand) older than the player file.
    @store.write_json("world/state/town.json", old_area)
    w, char = reload
    assert_equal [coin.id], char.items.map(&:id), "player copy is from the newer snapshot"
    assert_empty w.room("town:square").items
    assert_empty w.integrity_report

    # And the reverse: the area copy is newer than the player's file.
    @store.write_json("world/state/town.json", old_area.merge("snapshot" => 10_000))
    w, char = reload
    assert_empty char.items
    assert_equal [coin.id], w.room("town:square").items.map(&:id)
  end

  def test_integrity_report_detects_inconsistency
    coin = @world.spawn("town:coin", into: @square)
    assert_empty @world.integrity_report
    @alice.contents << coin # listed in two places
    refute_empty @world.integrity_report
  end

  def test_legacy_reid_option_still_available_but_unused_by_engine
    a = Item.new(id: "i-x", name: "x")
    @world.register(a)
    b = Item.new(id: "i-x", name: "y")
    @square.load_child(b)
    assert_nil @world.register(b, on_conflict: :dedupe)
    refute_includes @square.contents, b
  end
end
