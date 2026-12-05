# frozen_string_literal: true

require_relative "../test_helper"

# 0.10.0 autosave caches: area state bodies reused when an area did not
# change, and the fragment audit that replaced the periodic full
# re-serialisation.
class TestAutosaveCache < Minitest::Test
  include YamiMUD

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @engine = Engine.new(build_config(@root, "game" => { "content_packs" => %w[example], "start_room" => "sanctum:hall" })).boot!
    @world = @engine.world
    @area = @world.areas["sanctum"]
  end

  def teardown
    @engine.shutdown! unless @engine.state == :stopped
    super
  end

  def state(refresh: false) = @world.area_state_json(@area, 1, refresh: refresh)

  def test_cached_state_matches_a_fresh_serialisation
    proto = @world.create_prototype(@area, "pebble", "item", "name" => "a pebble")
    @world.spawn(proto.id, into: @world.room("sanctum:hall"))
    first = state
    assert_equal first, state, "nothing changed: the cached body is reused"
    assert_equal state(refresh: true), first
    # A marked change in the area is picked up.
    pebble = @world.spawn(proto.id, into: @world.room("sanctum:garden"))
    changed = state
    refute_equal first, changed
    assert_includes changed, pebble.id
    assert_equal state(refresh: true), changed
  end

  def test_audit_repairs_unmarked_changes
    proto = @world.create_prototype(@area, "pebble", "item", "name" => "a pebble")
    pebble = @world.spawn(proto.id, into: @world.room("sanctum:hall"))
    tx = Store::Transaction.new(@engine.store)
    @world.write_snapshot(tx, full: true, refresh: true)
    before = state
    # An in-place change nobody marked dirty: invisible to the caches...
    pebble.instance_variable_set(:@name, "a gleaming pebble")
    @world.instance_variable_get(:@dirty_states).clear
    assert_equal before, state
    # ...until the audit reaches it.
    assert_equal 1, @world.audit_fragments(10_000)
    assert_includes state, "a gleaming pebble"
    assert_equal 0, @world.audit_fragments(10_000)
    assert_equal 1, @world.audit_stats["stale_found"]
  end
end
