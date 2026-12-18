# frozen_string_literal: true

require_relative "../test_helper"

# (1.0.10) World::SeedExpansion: dependency-aware planning, partial
# application and resumption, validation before commit, interrupted
# transactions; ExpansionRunner#preview: truly read-only.
class TestSeedExpansion < Minitest::Test
  SE = YamiMUD::World::SeedExpansion

  def setup
    @dir = Dir.mktmpdir("yamimud-seedexp-")
    @pack = File.join(@dir, "content", "townpack")
    FileUtils.mkdir_p(File.join(@pack, "world", "expansions"))
    File.write(File.join(@pack, "pack.rb"), "# a test pack\n")
    @data = File.join(@dir, "data")
    @store = YamiMUD::Store.new(@data, fsync: false)
  end

  def teardown
    YamiMUD::Faults.clear!
    FileUtils.rm_rf(@dir)
  end

  def room(id, coords, exits = {}, extra = {})
    { "id" => "town:#{id}", "name" => id.capitalize, "description" => "The #{id}.", "coords" => coords,
      "exits" => exits.map { |d, to| { "direction" => d, "to" => "town:#{to}" } } }.merge(extra)
  end

  # The world as first seeded: a square and a gate.
  def base_area
    { "format" => 2, "key" => "town", "name" => "Town", "rooms" => [room("square", [0, 0, 0], "north" => "gate"),
                                                                       room("gate", [0, 1, 0], "south" => "square")],
      "prototypes" => [{ "id" => "town:guard", "kind" => "npc", "data" => { "name" => "a guard" } }],
      "resets" => [{ "id" => "g1", "type" => "npc", "proto" => "town:guard", "room" => "town:gate", "limit" => 1 }],
      "records" => {} }
  end

  # The pack's current seed: the base plus a market (east of the square)
  # with a merchant, his reset and his shop, and a well (north of the market).
  def seed_area
    a = base_area
    a["rooms"][0]["exits"] << { "direction" => "east", "to" => "town:market" }
    a["rooms"] << room("market", [1, 0, 0], "west" => "square", "north" => "well")
    a["rooms"] << room("well", [1, 1, 0], "south" => "market")
    a["prototypes"] << { "id" => "town:merchant", "kind" => "npc", "data" => { "name" => "a merchant" } }
    a["prototypes"] << { "id" => "town:apple", "kind" => "item", "data" => { "name" => "an apple" } }
    a["resets"] << { "id" => "m1", "type" => "npc", "proto" => "town:merchant", "room" => "town:market", "limit" => 1 }
    a["resets"] << { "id" => "a1", "type" => "item", "proto" => "town:apple", "room" => "town:well", "limit" => 1 }
    a["records"] = { "shop" => { "market_stall" => { "keeper" => "town:merchant", "room" => "town:market", "sells" => ["town:apple"] } },
                     "quest" => { "fetch_water" => { "giver" => "town:merchant", "objectives" => ["visit:town:well", "collect:town:apple:1"] } } }
    a
  end

  def write_seed(area = seed_area) = File.write(File.join(@pack, "world", "town.json"), JSON.generate(area))

  def manifest(name, additions, order: nil)
    m = { "format" => 1, "pack" => "townpack", "name" => name, "additions" => { "town" => additions } }
    m["order"] = order if order
    File.write(File.join(@pack, "world", "expansions", "#{name}.json"), JSON.generate(m))
  end

  def market_manifest
    manifest("1.1", { "rooms" => %w[town:market town:well], "exits" => [{ "room" => "town:square", "direction" => "east" }],
                      "prototypes" => %w[town:merchant town:apple], "resets" => %w[m1 a1],
                      "records" => { "shop" => ["market_stall"], "quest" => ["fetch_water"] } })
  end

  def seed_world!(area = base_area)
    @store.write_json("world/areas/town.json", area)
    @store.write_json(YamiMUD::Content::Loader::SEEDED_FILE, { "town" => { "pack" => "townpack" } })
  end

  def exp = SE.new(store: @store, packs: { "townpack" => @pack })
  def area = @store.read_json("world/areas/town.json")
  def ids(kind) = Array(area[kind]).map { |x| x["id"] }

  # Everything is planned with its dependencies; applying adds it all once.
  def test_a_clean_expansion_applies_once
    write_seed
    market_manifest
    seed_world!
    plan = exp.plan
    assert_empty plan.conflicts
    assert plan.valid?, plan.problems.inspect
    assert_equal({ "exits" => 4, "prototypes" => 2, "records" => 2, "resets" => 2, "rooms" => 2 }, plan.added.to_h)
    shop = plan.items.find { |i| i.key == "record:town:shop/market_stall" }
    assert_includes shop.deps, "item:room:town:town:market"
    assert_includes shop.deps, "item:prototype:town:town:merchant"
    exp.apply!(plan)
    assert_equal %w[town:gate town:market town:square town:well], ids("rooms").sort
    led = @store.read_json(SE::APPLIED_FILE)["townpack:1.1"]
    assert_equal "applied", led["state"]
    assert(led["items"].values.all? { |s| s["state"] == "completed" })
    again = exp.plan
    assert_empty again.expansions, "applied: nothing pending"
    assert_empty again.writes
  end

  # A conflict takes everything that depends on it along: a builder's
  # different room "town:market" means its exits, the merchant's reset in
  # it, the shop and the quest naming it, and the well (reachable only
  # through it) and the apple reset in the well, are all left out. Nothing
  # left dangles; the expansion is partial; resolving the conflict and
  # running again completes it without redoing (or undoing) anything.
  def test_conflicts_take_their_dependents_and_resume_after_resolution
    write_seed
    market_manifest
    w = base_area
    w["rooms"] << room("market", [5, 5, 0], {}, "description" => "A builder's market.")
    w["rooms"][0]["exits"] << { "direction" => "east", "to" => "town:market" }
    seed_world!(w)
    plan = exp.plan
    roots = plan.items.select { |i| i.state == "skipped" && !i.why.include?("depends on") }.map(&:key)
    assert_includes roots, "room:town:town:market"
    gone = plan.items.reject { |i| %w[planned present completed].include?(i.state) }.map(&:key)
    %w[reset:town:m1 record:town:shop/market_stall record:town:quest/fetch_water room:town:town:well reset:town:a1 exit:town:town:market>north].each do |k|
      assert_includes gone, k, "#{k} depends on the conflict"
    end
    assert plan.valid?, plan.problems.inspect
    assert_match(/Left out with them/, exp.report(plan))
    assert_raises(YamiMUD::StorageError) { exp.apply!(plan) }
    exp.apply!(plan, skip_conflicts: true)
    led = @store.read_json(SE::APPLIED_FILE)["townpack:1.1"]
    assert_equal "partial", led["state"]
    assert_equal "completed", led["items"]["prototype:town:town:merchant"]["state"]
    assert_equal "skipped", led["items"]["record:town:shop/market_stall"]["state"]
    refute(area.dig("records", "shop")&.key?("market_stall"), "nothing naming the conflicting room")
    refute_includes ids("resets"), "m1"
    assert_includes ids("prototypes"), "town:merchant", "independent additions went in"
    # a builder edits an addition that went in; the administrator resolves the conflict
    a = area
    a["prototypes"].find { |p| p["id"] == "town:merchant" }["data"]["name"] = "a builder's merchant"
    a["rooms"].delete_if { |r| r["id"] == "town:market" }
    a["rooms"][0]["exits"].delete_if { |e| e["direction"] == "east" }
    @store.write_json("world/areas/town.json", a)
    plan = exp.plan
    assert_empty plan.conflicts
    assert_match(/partially applied .*resuming/, plan.notes.join)
    exp.apply!(plan)
    assert_equal "applied", @store.read_json(SE::APPLIED_FILE)["townpack:1.1"]["state"]
    assert_equal "a builder's merchant", area["prototypes"].find { |p| p["id"] == "town:merchant" }["data"]["name"], "completed items are never redone"
    assert area.dig("records", "shop", "market_stall")
  end

  # Identical definitions are "present"; different ones conflict; a
  # reference to nothing fails the item (and its dependents).
  def test_identical_conflicting_and_missing_definitions
    s = seed_area
    s["records"]["quest"]["fetch_water"]["objectives"] << "kill:town:nobody"
    write_seed(s)
    market_manifest
    w = base_area
    w["prototypes"] << { "id" => "town:apple", "kind" => "item", "data" => { "name" => "an apple" } } # identical
    w["prototypes"] << { "id" => "town:merchant", "kind" => "npc", "data" => { "name" => "someone else" } } # different
    seed_world!(w)
    plan = exp.plan
    st = plan.items.to_h { |i| [i.key, i] }
    assert_equal "present", st["prototype:town:town:apple"].state
    assert_equal "skipped", st["prototype:town:town:merchant"].state
    assert_match(/different definition/, st["prototype:town:town:merchant"].why)
    assert_equal "failed", st["record:town:quest/fetch_water"].state
    assert_match(/refers to town:nobody/, st["record:town:quest/fetch_water"].why)
    assert_match(/depends on prototype:town:town:merchant/, st["reset:town:m1"].why)
  end

  # Two additions in one expansion (or two expansions) claiming one id with
  # different definitions, or one coordinate, conflict; expansions are
  # planned in version order (1.10 after 1.9).
  def test_conflicts_within_the_expansion_and_version_order
    write_seed
    market_manifest
    s = seed_area
    other = File.join(@pack, "world", "expansions", "1.10.json")
    File.write(other, JSON.generate("format" => 1, "name" => "1.10", "additions" => { "town" => { "rooms" => ["town:tower"] } }))
    s["rooms"] << room("tower", [1, 1, 0], "west" => "gate") # the well's coordinates
    s["rooms"][1]["exits"] << { "direction" => "east", "to" => "town:tower" }
    write_seed(s)
    seed_world!
    plan = exp.plan
    assert_equal %w[townpack:1.1 townpack:1.10], plan.expansions, "1.1 before 1.10"
    tower = plan.items.find { |i| i.key == "room:town:town:tower" }
    assert_equal "skipped", tower.state
    assert_match(/town:well's coordinates/, tower.why)
    assert_equal "skipped", plan.items.find { |i| i.key == "exit:town:town:tower>west" }.state
    assert_equal %w[townpack:1.1 townpack:1.10], SE.manifests(@pack).map { |m| "townpack:#{m['name']}" }
  end

  # A new room no exit would lead to is left out, with what is in it.
  def test_an_unreachable_room_is_left_out
    write_seed
    market_manifest
    w = base_area
    w["rooms"][0]["exits"] << { "direction" => "east", "to" => "town:gate" } # the square's east is taken
    seed_world!(w)
    plan = exp.plan
    st = plan.items.to_h { |i| [i.key, i] }
    assert_equal "skipped", st["exit:town:town:square>east"].state
    assert_match(/unreachable/, st["room:town:town:market"].why)
    assert_equal "skipped", st["room:town:town:well"].state
    assert_equal "skipped", st["reset:town:a1"].state
    exp.apply!(plan, skip_conflicts: true)
    assert_empty(Array(area["rooms"]).select { |r| %w[town:market town:well].include?(r["id"]) })
    area["rooms"].each { |r| r["exits"].each { |e| assert_includes ids("rooms"), e["to"], "no dangling exit" } }
  end

  # An apply cut off part-way (a crash while the files are written) is
  # completed from the storage journal at the next open: all or nothing.
  def test_an_interrupted_apply_is_all_or_nothing
    write_seed
    market_manifest
    seed_world!
    plan = exp.plan
    n = 0
    YamiMUD::Faults.inject(:apply_op) { |path:| raise Errno::EIO, "power loss" if (n += 1) == 2 && path }
    assert_raises(YamiMUD::StorageError) { exp.apply!(plan) }
    YamiMUD::Faults.clear!
    reopened = YamiMUD::Store.new(@data, fsync: false)
    reopened.recover!
    led = reopened.read_json(SE::APPLIED_FILE)
    assert_equal "applied", led["townpack:1.1"]["state"], "the journalled transaction is completed"
    assert(reopened.read_json("world/areas/town.json")["rooms"].any? { |r| r["id"] == "town:market" })
    assert_empty SE.new(store: reopened, packs: { "townpack" => @pack }).plan.expansions
  end

  # A plan whose world wouldn't validate is never written.
  def test_an_invalid_plan_is_refused
    write_seed
    market_manifest
    seed_world!
    plan = exp.plan
    plan.problems << "made up"
    assert_raises(YamiMUD::StorageError) { exp.apply!(plan) }
    assert_nil @store.read_json(SE::APPLIED_FILE)
  end

  # The preview is read-only, also with recovery pending: the journal, the
  # data files, the universe record, fallback journals and ledgers are
  # unchanged byte for byte; the requirement is reported; the preview is
  # computed on an isolated copy where the recovery was replayed.
  def test_the_preview_changes_nothing_even_with_recovery_pending
    write_seed
    market_manifest
    fb = File.join(@dir, "fallback")
    st = YamiMUD::Store.new(@data, fsync: false, fallback_dir: fb)
    st.write_json("world/areas/town.json", base_area)
    st.write_json(YamiMUD::Content::Loader::SEEDED_FILE, { "town" => { "pack" => "townpack" } })
    YamiMUD::Migrator.new(st).migrate!
    # a committed transaction not yet applied (crash after the journal write)
    w = base_area
    w["rooms"][1]["name"] = "The Old Gate"
    YamiMUD::Faults.inject(:apply_op) { |path:| raise Errno::EIO, "crash" if path }
    assert_raises(YamiMUD::StorageError) { YamiMUD::Store.new(@data, fsync: false).write_json("world/areas/town.json", w) }
    YamiMUD::Faults.clear!
    snapshot = lambda do
      Dir.glob("#{@dir}/**/*", File::FNM_DOTMATCH).reject { |f| f.include?("/content/") }.select { |f| File.file?(f) }.sort
         .to_h { |f| [f, File.binread(f)] }
    end
    before = snapshot.call
    dirs_before = Dir.glob("#{@dir}/**/*", File::FNM_DOTMATCH).select { |f| File.directory?(f) }.sort
    cfg = YamiMUD::Config.load(nil, root: @dir, overrides: {
                                 "storage" => { "data_dir" => @data, "fallback_dir" => fb, "fsync" => false },
                                 "game" => { "content_dir" => File.join(@dir, "content"), "content_packs" => ["townpack"] }
                               })
    r = YamiMUD::World::ExpansionRunner.new(cfg).preview
    assert_equal before, snapshot.call, "nothing written"
    assert_equal dirs_before, Dir.glob("#{@dir}/**/*", File::FNM_DOTMATCH).select { |f| File.directory?(f) }.sort, "nothing created"
    assert_match(/Requirement before applying: \d+ journalled transaction/, r.text)
    assert_match(/isolated temporary copy/, r.text)
    assert_match(/Would add: .*2 rooms/, r.text)
    assert_equal ["townpack:1.1"], r.summary["pending"]
  end

  # The same with this universe's fallback journal holding transactions
  # (the primary disk failed): nothing replayed, nothing written.
  def test_the_preview_changes_nothing_with_fallback_transactions_pending
    write_seed
    market_manifest
    fb = File.join(@dir, "fallback")
    st = YamiMUD::Store.new(@data, fsync: false, fallback_dir: fb)
    st.write_json("world/areas/town.json", base_area)
    st.write_json(YamiMUD::Content::Loader::SEEDED_FILE, { "town" => { "pack" => "townpack" } })
    YamiMUD::Migrator.new(st).migrate!
    YamiMUD::Faults.inject(:journal_append) { |path:| raise Errno::EIO, "primary disk" unless path.include?("fallback") }
    w = base_area
    w["rooms"][1]["name"] = "The New Gate"
    st.write_json("world/areas/town.json", w)
    YamiMUD::Faults.clear!
    assert st.fallback_active?
    snapshot = -> { Dir.glob("#{@dir}/**/*", File::FNM_DOTMATCH).reject { |f| f.include?("/content/") }.select { |f| File.file?(f) }.sort.to_h { |f| [f, File.binread(f)] } }
    before = snapshot.call
    cfg = YamiMUD::Config.load(nil, root: @dir, overrides: {
                                 "storage" => { "data_dir" => @data, "fallback_dir" => fb, "fsync" => false },
                                 "game" => { "content_dir" => File.join(@dir, "content"), "content_packs" => ["townpack"] }
                               })
    r = YamiMUD::World::ExpansionRunner.new(cfg).preview
    assert_equal before, snapshot.call, "nothing written or replayed"
    assert_match(/1 transaction\(s\) in this universe's fallback journal/, r.text)
    assert_match(/Would add: .*2 rooms/, r.text)
  end

  # A repair replaces a definition only where the world still has it as a
  # known earlier release seeded it; a builder's change is kept and noted.
  def test_repairs_replace_only_unchanged_definitions
    old_guard = { "id" => "town:guard", "kind" => "npc", "data" => { "name" => "a guard" } }
    s = seed_area
    s["prototypes"][0] = { "id" => "town:guard", "kind" => "npc", "data" => { "name" => "a guard", "combat" => { "behavior" => "protective" } } }
    s["resets"][0] = s["resets"][0].merge("respawn" => 300)
    write_seed(s)
    manifest("1.2", { "repairs" => { "prototypes" => { "town:guard" => [SE.digest(old_guard)] },
                                     "resets" => { "g1" => [SE.digest(base_area["resets"][0])] } } })
    seed_world!
    plan = exp.plan
    assert_equal({ "repairs" => 2 }, plan.added.to_h)
    exp.apply!(plan)
    assert_equal "protective", area["prototypes"].find { |p| p["id"] == "town:guard" }.dig("data", "combat", "behavior")
    assert_equal 300, area["resets"].find { |r| r["id"] == "g1" }["respawn"]
    assert_equal "applied", @store.read_json(SE::APPLIED_FILE)["townpack:1.2"]["state"]
    # a world whose builders changed the guard keeps their guard
    FileUtils.rm_rf(@data)
    @store = YamiMUD::Store.new(@data, fsync: false)
    w = base_area
    w["prototypes"][0]["data"]["name"] = "a builder's guard"
    seed_world!(w)
    plan = exp.plan
    assert_equal({ "repairs" => 1 }, plan.added.to_h, "only the unchanged reset")
    assert_match(/town:guard was changed in this world; it is kept/, plan.notes.join)
    exp.apply!(plan)
    assert_equal "a builder's guard", area["prototypes"].find { |p| p["id"] == "town:guard" }.dig("data", "name")
    assert_equal "applied", @store.read_json(SE::APPLIED_FILE)["townpack:1.2"]["state"], "a kept change is not a failure"
  end

  # A hot reboot (copyover) is refused while the packs on disk bring an
  # expansion this world hasn't applied: it needs maintenance.
  def test_copyover_is_refused_while_an_expansion_is_pending
    write_seed
    seed_world!
    market_manifest
    pack = @pack
    config = Object.new
    config.define_singleton_method(:path) { nil }
    config.define_singleton_method(:[]) { |k| k == "game.content_packs" ? ["townpack"] : nil }
    loader = Object.new
    loader.define_singleton_method(:loaded) { { "townpack" => true } }
    loader.define_singleton_method(:check) { |_n| true }
    loader.define_singleton_method(:pack_dir) { |_n| pack }
    store = @store
    engine = Object.new
    { config: config, loader: loader, store: store }.each { |k, v| engine.define_singleton_method(k) { v } }
    copyover = YamiMUD::Engine::Copyover.new(engine)
    err = assert_raises(YamiMUD::Error) { copyover.preflight! }
    assert_match(/world expansion townpack:1\.1 is not applied: it needs maintenance/, err.message)
    exp.apply!(exp.plan)
    assert copyover.preflight!, "once applied, a copyover may go ahead"
  end
end
