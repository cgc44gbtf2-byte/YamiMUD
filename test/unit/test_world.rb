# frozen_string_literal: true

require_relative "../test_helper"

class TestWorld < Minitest::Test
  include YamiMUD

  def setup
    @dir = tmpdir
    @store = Store.new(@dir, fsync: false)
    @events = EventBus.new
    @sched = Scheduler.new
    @world = World.new(store: @store, events: @events, scheduler: @sched)
    @area = @world.create_area("town", "Town")
    @square = @world.create_room(@area, "square", "Town Square")
    @inn = @world.create_room(@area, "inn", "The Inn")
    @world.link(@square, "north", @inn)
    @world.link(@inn, "south", @square)
  end

  def bag_proto
    @world.create_prototype(@area, "bag", "item", "name" => "a leather bag", "flags" => ["container"], "capacity" => 2)
  end

  def test_containment_and_nesting
    bag = @world.spawn(bag_proto.id, into: @square)
    coin = @world.spawn(@world.create_prototype(@area, "coin", "item", "name" => "a coin").id, into: @square)
    coin.move_to(bag)
    assert_equal bag, coin.location
    assert_equal @square, coin.room
    assert_raises(ValidationError) { bag.move_to(bag) }
    big = @world.spawn("town:bag", into: @square)
    big.move_to(bag)
    assert_raises(ValidationError, "cycle") { bag.move_to(big) }
  end

  def test_capacity
    bag = @world.spawn(bag_proto.id, into: @square)
    rock = @world.create_prototype(@area, "rock", "item", "name" => "a rock")
    2.times { @world.spawn(rock.id, into: bag) }
    assert_raises(ValidationError) { @world.spawn(rock.id, into: bag) }
  end

  def test_targeting
    rock = @world.create_prototype(@area, "rock", "item", "name" => "a grey rock", "keywords" => %w[rock grey])
    a = @world.spawn(rock.id, into: @square)
    b = @world.spawn(rock.id, into: @square)
    assert_equal a, Targeting.find(@square.items, "rock")
    assert_equal b, Targeting.find(@square.items, "2.gre")
    assert_equal 2, Targeting.find_all(@square.items, "all.rock").size
    assert_nil Targeting.find(@square.items, "3.rock")
  end

  def test_resets_respect_limits_and_pickup
    rock = @world.create_prototype(@area, "rock", "item", "name" => "a rock")
    @world.add_reset(@area, type: "item", proto: rock.id, room: @square.id, limit: 2)
    @world.reset_area(@area)
    @world.reset_area(@area)
    assert_equal 2, @square.items.size

    char = Character.new(id: "c-1", name: "Tess", account_name: "tess")
    @world.place_character(char, @square)
    item = @square.items.first
    item.move_to(char)
    @world.release_spawn(item)
    assert_nil item.spawned_by
    @world.reset_area(@area)
    assert_equal 2, @square.items.size
  end

  def test_move_actor_broadcasts_and_publishes
    seen = []
    @events.subscribe(:actor_entered) { |e| seen << e[:room].id }
    watcher_out = []
    watcher = Character.new(id: "c-w", name: "Watcher", account_name: "w")
    watcher.define_singleton_method(:send_text) { |m| watcher_out << m }
    @world.place_character(watcher, @inn)
    mover = Character.new(id: "c-m", name: "Mover", account_name: "m")
    @world.place_character(mover, @square)
    @world.move_actor(mover, @inn, direction: "north")
    assert_equal @inn, mover.room
    assert_equal ["town:inn"], seen
    assert_equal ["Mover arrives from the south."], watcher_out
  end

  def test_save_and_reload_roundtrip
    bag = @world.spawn(bag_proto.id, into: @square)
    @world.spawn(@world.create_prototype(@area, "gem", "item", "name" => "a gem").id, into: bag)
    @square[:lighting] = "bright"
    @world.add_reset(@area, type: "item", proto: "town:gem", room: @inn.id)
    @store.transaction { |tx| @world.save(tx) }

    w2 = World.new(store: @store, events: EventBus.new, scheduler: Scheduler.new).load!
    sq = w2.room("town:square")
    assert_equal "bright", sq[:lighting]
    assert_equal "town:inn", sq.get_exit("north").to
    loaded_bag = sq.items.first
    assert_equal "a leather bag", loaded_bag.name
    assert_equal "a gem", loaded_bag.contents.first.name
    assert_equal w2, loaded_bag.contents.first.world
    assert_equal 1, w2.areas["town"].resets.size
  end

  def test_duplicate_ids_are_reassigned_on_conflict
    a = Item.new(id: "i-dup", name: "one")
    b = Item.new(id: "i-dup", name: "two")
    @world.register(a)
    assert_raises(ValidationError) { @world.register(b) }
    @world.register(b, on_conflict: :reid)
    refute_equal "i-dup", b.id
    assert_equal b, @world.find(b.id)
  end

  def test_corrupt_state_item_is_skipped
    @store.transaction { |tx| @world.save(tx) }
    @store.write_json(World::STATE_FILE, { "rooms" => { "town:square" => [{ "name" => "no id" }, { "id" => "i-ok", "name" => "fine" }], "gone:room" => [] } })
    w2 = World.new(store: @store, events: EventBus.new, scheduler: Scheduler.new).load!
    assert_equal ["fine"], w2.room("town:square").items.map(&:name)
  end

  def test_bootstrap_room
    w = World.new(store: Store.new(tmpdir), events: EventBus.new, scheduler: Scheduler.new)
    room = w.ensure_bootstrap!("limbo:void")
    assert_equal "limbo:void", room.id
    assert_same room, w.ensure_bootstrap!("limbo:void")
  end

  def test_props_reject_non_json
    assert_raises(ValidationError) { @square[:bad] = Object.new }
  end
end
