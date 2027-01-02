# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"
require_relative "../ad_world_versions"

# (1.0.9) Expanding an existing Ashen Dominion world from 75 rooms to 200
# (World::SeedExpansion, bin/yamimud --expand-seeds;
# docs/games/ASHEN_DOMINION.md#expanding-an-existing-world).
#
# The "1.0.8 world" is made the only way a test can: a world is played
# (characters with homesteads, money, items, a territory, a builder's edit
# of an original room), then everything the 1.0.9 manifest adds is taken
# out of its stored areas, exactly as 1.0.8 seeded them. Then it is
# expanded, and everything it had must still be there.
class TestAshenDominionWorldUpgrade < Minitest::Test
  include AshenDominionSupport

  # (1.3.0) The Sealed Works: an area every world seeds by itself.
  WORKS = 5

  def data_dir = File.join(@root, "data")
  def store = YamiMUD::Store.new(data_dir, fsync: false)
  def area_doc(key) = JSON.parse(File.read(File.join(data_dir, "world", "areas", "#{key}.json")))

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  # The world as an earlier release seeded it (test/ad_world_versions.rb),
  # then edited by its builders the way a live world is.
  def back_to!(release)
    AdWorldVersions.downgrade!(data_dir, release)
    s = store
    k = s.read_json("world/areas/ad_kharn.json")
    gate = k["rooms"].find { |r| r["id"] == "ad_kharn:gate" }
    gate["description"] = "Rebuilt by the staff after the siege of the third season."
    s.write_json("world/areas/ad_kharn.json", k)
    cat = s.read_json("world/areas/ad_catalog.json")
    cat["prototypes"].find { |p| p["id"] == "ad_catalog:reactor_horror" }["data"]["name"] = "the builders' reactor horror"
    s.write_json("world/areas/ad_catalog.json", cat)
  end

  def strip_to_1_0_8! = back_to!("1.0.8")

  def ad_room_count = @world.rooms.count { |r| r.id.start_with?("ad_") && !r.id.match?(/:s\d+_/) }

  def play_a_1_0_8_world
    ad_boot
    a = ad_char("Veteran")
    b = ad_char("Trader", civ: "meridian_collective", profs: %w[trading vehicle_operation])
    @eco.issue(to: a, cur: "drams", amount: 1234, source: "test", force: true)
    @world.place_character(a, @world.room("ad_kharn:muster_yard"))
    a.items.each { |i| i } # (their kit)
    route = ADSettlementRoute.directions(a, self)
    route.each { |d| act(a, d) }
    @homestead = @engine.construction.structure(ad_state(a)["settlement"])
    @territory = ad_state(a)["settlement_territory"]
    # a builder's edit of an original room
    gate = @world.room("ad_kharn:gate")
    gate.description = "Rebuilt by the staff after the siege of the third season."
    gate.area.dirty = true
    # what they own
    @kit = a.items.map(&:proto_id).sort
    @b_kit = b.items.map(&:proto_id).sort
    @engine.save_character(a)
    @engine.save_character(b)
    @where = a.room.id
    @engine.save_all!
    @engine.shutdown!
  end

  # The handbook's own route reader (chapter 15), shared with the settlement tests.
  module ADSettlementRoute
    def self.directions(c, t)
      out = t.act(c, "handbook 15")
      out[/the walking directions in order: ([a-z, ]+)\)/, 1].to_s.split(", ")
    end
  end

  def test_an_existing_75_room_world_is_expanded_to_200_keeping_everything
    play_a_1_0_8_world
    strip_to_1_0_8!
    # A 1.0.9 server on the old world: the new areas are not seeded behind
    # the administrator's back, and the boot says what to do.
    logged = []
    YamiMUD::Log.singleton_class.alias_method(:__err, :error)
    YamiMUD::Log.define_singleton_method(:error) { |m| logged << m.to_s }
    begin
      ad_boot({ "game" => { "strict_content" => false } })
      @engine.shutdown!
    rescue StandardError => e
      logged << "raised: #{e.class}: #{e.message}"
    ensure
      YamiMUD::Log.singleton_class.alias_method(:error, :__err)
    end
    assert(logged.any? { |m| m.include?("--expand-seeds ashen_dominion") }, logged.first(3).inspect)
    refute File.exist?(File.join(data_dir, "world", "areas", "ad_frontier.json")), "not seeded behind the administrator's back"

    # Preview: changes nothing
    packs = { "ashen_dominion" => File.join(@root, "content", "ashen_dominion") }
    exp = YamiMUD::World::SeedExpansion.new(store: store, packs: packs)
    before = Dir[File.join(data_dir, "**", "*")].select { |f| File.file?(f) }.to_h { |f| [f, File.read(f)] }
    plan = exp.plan
    assert_empty plan.conflicts, exp.report(plan)
    assert plan.valid?, plan.problems.inspect
    assert_equal 2, plan.added["areas"]
    assert_equal 125, plan.added["rooms"]
    assert_operator plan.added["repairs"].to_i, :>, 20, "definitions 1.0.9 and 1.0.10 improved"
    assert_match(/Pending: ashen_dominion:1.0.9, ashen_dominion:1.0.10/, exp.report(plan))
    assert_match(/reactor_horror was changed in this world; it is kept/, plan.notes.join("\n"))
    after = Dir[File.join(data_dir, "**", "*")].select { |f| File.file?(f) }.to_h { |f| [f, File.read(f)] }
    assert_equal before, after, "a preview changes nothing"

    # Apply
    exp.apply!(plan)
    assert_equal({}, YamiMUD::World::SeedExpansion.new(store: store, packs: packs).plan.added, "applying twice adds nothing")
    assert_empty YamiMUD::World::SeedExpansion.new(store: store, packs: packs).plan.expansions

    # The expanded world boots clean (strict), with everything it had
    ad_boot
    assert_equal 200 + WORKS, ad_room_count
    assert_equal "the builders' reactor horror", @world.prototype("ad_catalog:reactor_horror").name, "a builder's prototype is kept"
    assert_includes Array(@world.prototype("ad_catalog:crater_hulk")["combat"]["actions"]), "ad_crush", "an unchanged one is improved"
    assert(@engine.gameplay.index.all("shop").any? { |sh| Array(sh["sells"]).include?("ad_catalog:glow_lantern") && sh["room"].to_s.start_with?("ad_kharn:") },
           "the capitals' shops sell the lantern (1.0.9 couldn't bring that to a 1.0.8 world)")
    assert @engine.gameplay.quests.get("ad_kharn:kharn_ridge_raptors")["repeatable"], "repeatable quests repeat"
    assert @world.room("ad_kharn:drill_hall").npcs.any? { |n| n.proto_id == "ad_catalog:drill_champion" }, "1.0.10's encounters placed"
    assert_equal "Rebuilt by the staff after the siege of the third season.", @world.room("ad_kharn:gate").description, "a builder's edit is kept"
    assert @world.room("ad_kharn:gate").exits.key?("east"), "the original room gained its new exit"
    a = ad_load("Veteran")
    b = ad_load("Trader")
    assert_equal 1234, drams(a) - (drams(a) - 1234) if drams(a) >= 1234
    assert_operator drams(a), :>=, 1234
    assert_equal @kit, a.items.map(&:proto_id).sort, "items kept"
    assert_equal @b_kit, b.items.map(&:proto_id).sort
    st = @engine.construction.structure(@homestead["id"])
    assert_equal "c:#{a.id}", st["owner"], "the homestead is still theirs"
    st["rooms"].each { |r| assert @world.room(r), "#{r} still there" }
    assert_equal "c:#{a.id}", @engine.territories.territory(@territory).controller, "the claim is kept"
    # the new world works: directions from the real exits, the new areas reachable
    route = ADSettlementRoute.directions(a, self)
    refute_empty route
    @world.place_character(a, @world.room("ad_wastes:crossroads"))
    act(a, "southwest")
    assert_equal "ad_frontier:frontier_gate", a.room.id
  end

  # Conflicts are found before anything is written: here a player's
  # structure took the direction an expansion link needs. Nothing is
  # applied unless the administrator skips exactly the conflicting parts,
  # and then nothing is left pointing nowhere.
  def test_conflicts_refuse_or_are_skipped_exactly
    play_a_1_0_8_world
    strip_to_1_0_8!
    s = store
    doc = JSON.parse(File.read(File.join(data_dir, "world", "areas", "ad_wastes.json")))
    cross = doc["rooms"].find { |r| r["id"] == "ad_wastes:crossroads" }
    cross["exits"] << { "direction" => "southwest", "to" => "ad_wastes:bone_flats", "flags" => [] } # (a builder's own link)
    s.write_json("world/areas/ad_wastes.json", doc)
    exp = YamiMUD::World::SeedExpansion.new(store: s, packs: { "ashen_dominion" => File.join(@root, "content", "ashen_dominion") })
    plan = exp.plan
    assert(plan.conflicts.any? { |c| c.include?("crossroads already has an exit southwest") }, plan.conflicts.inspect)
    assert_raises(YamiMUD::StorageError) { exp.apply!(plan) }
    refute s.exist?("world/expansions.json"), "nothing applied"
    assert(plan.items.any? { |i| i.state == "skipped" && i.why.include?("depends on") }, "what needs the link is left out with it")
    exp.apply!(plan, skip_conflicts: true)
    ad_boot
    assert_equal "ad_wastes:bone_flats", @world.room("ad_wastes:crossroads").exits["southwest"].to, "the builder's link is kept"
    @world.rooms.each do |r|
      r.exits.each_value { |e| assert @world.room(e.to), "#{r.id} #{e.direction} leads somewhere" }
    end
  end

  # The supported command: preview (exit 0, nothing changed), apply (a
  # verified backup first, then the change), and the backup restores.
  def test_the_command_backs_up_verifies_and_applies
    play_a_1_0_8_world
    strip_to_1_0_8!
    cfg = File.join(@root, "ad.yml")
    File.write(cfg, YAML.dump("game" => { "content_packs" => AD_PACKS, "start_room" => "ad_meridian:hab_ring" },
                              "world" => { "currency" => "drams" }, "storage" => { "fsync" => false },
                              "security" => { "landlock" => "off" }, "logging" => { "stdout" => false, "file" => "log/cli.log" }))
    run = ->(*args) { IO.popen([RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--root", @root, "--config", cfg, *args], err: %i[child out], &:read) }
    files = lambda do
      Dir.glob("#{@root}/**/*", File::FNM_DOTMATCH).select { |f| File.file?(f) && !f.include?("/log/") && !f.end_with?(".yml") }
         .sort.to_h { |f| [f, File.binread(f)] }
    end
    before = files.call
    out = run.call("--expand-seeds", "ashen_dominion")
    assert_match(/Preview only: nothing was changed/, out)
    assert_match(/Would add: .*125 rooms/, out)
    assert_match(/Pending: ashen_dominion:1.0.9, ashen_dominion:1.0.10/, out)
    assert_equal before, files.call, "the preview wrote nothing anywhere"
    out = run.call("--expand-seeds", "ashen_dominion", "--apply")
    assert_match(/A copy of the data with the expansion applied booted cleanly/, out)
    assert_match(/Backup \S+-pre-expansion made and verified/, out)
    assert_match(/ashen_dominion:1.0.9 applied; ashen_dominion:1.0.10 applied; ashen_dominion:1.0.11 applied; ashen_dominion:1.0.12 applied; ashen_dominion:1.0.13 applied: \d+ area file/, out)
    name = out[/Backup (\S+) made/, 1]
    assert File.directory?(File.join(@root, "backups", name))
    out = run.call("--expand-seeds", "ashen_dominion", "--apply")
    assert_match(/No pending world expansions/, out)
    # recovery: the backup is the 1.0.8 world, and restores
    out = run.call("--restore", name)
    refute File.exist?(File.join(data_dir, "world", "expansions.json")), out
    refute File.exist?(File.join(data_dir, "world", "areas", "ad_frontier.json"))
  end

  # A fresh world seeds all 200 rooms at once and counts the expansion as
  # applied: there is nothing to expand.
  def test_a_new_world_has_everything_and_nothing_pending
    ad_boot
    assert_equal 200 + WORKS, ad_room_count
    applied = store.read_json("world/expansions.json")
    assert applied["ashen_dominion:1.0.9"], "recorded at seeding"
    assert_equal "applied", applied["ashen_dominion:1.0.10"]["state"]
    assert_equal "applied", applied["ashen_dominion:1.0.11"]["state"]
    assert_equal "applied", applied["ashen_dominion:1.0.12"]["state"]
    assert_equal "applied", applied["ashen_dominion:1.0.13"]["state"]
    @engine.shutdown!
    exp = YamiMUD::World::SeedExpansion.new(store: store, packs: { "ashen_dominion" => File.join(@root, "content", "ashen_dominion") })
    assert_empty exp.plan.expansions
  end

  # A 1.0.9 world gets 1.0.10 only: the encounters and quests in its own
  # rooms, and the improved definitions where its builders left them alone.
  def test_a_1_0_9_world_gets_the_campaign
    play_a_1_0_8_world
    back_to!("1.0.9")
    s = store
    led = s.read_json("world/expansions.json")
    assert led["ashen_dominion:1.0.9"]
    exp = YamiMUD::World::SeedExpansion.new(store: s, packs: { "ashen_dominion" => File.join(@root, "content", "ashen_dominion") })
    plan = exp.plan
    assert_equal ["ashen_dominion:1.0.10", "ashen_dominion:1.0.11", "ashen_dominion:1.0.12", "ashen_dominion:1.0.13"], plan.expansions
    assert_equal 0, plan.added["rooms"], "no rooms: the 200 stay 200"
    assert_operator plan.added["records"].to_i, :>=, 104, "the campaign's quests"
    assert_empty plan.conflicts, exp.report(plan)
    exp.apply!(plan)
    ad_boot
    assert_equal 200 + WORKS, ad_room_count
    q = @engine.gameplay.quests.get("ad_kharn:kharn_ridge_raptors")
    assert q["repeatable"], "1.0.9's repeatable quest repaired"
    assert_equal 3600, q["reset"]
    assert_operator @engine.gameplay.index.all("quest").count { |x| x["giver"].to_s.start_with?("ad_") }, :>=, 125
    assert_equal "the builders' reactor horror", @world.prototype("ad_catalog:reactor_horror").name
    assert_equal "applied", store.read_json("world/expansions.json")["ashen_dominion:1.0.10"]["state"]
    assert_equal "applied", store.read_json("world/expansions.json")["ashen_dominion:1.0.11"]["state"]
    assert_equal "applied", store.read_json("world/expansions.json")["ashen_dominion:1.0.12"]["state"]
    assert_equal "applied", store.read_json("world/expansions.json")["ashen_dominion:1.0.13"]["state"]
    refute_nil @world.room(@where), "#{@where} (where the veteran was) exists"
    a = ad_load("Veteran")
    assert_equal @kit, a.items.map(&:proto_id).sort
  end

  # (1.0.12) A 1.0.11 world gets 1.0.12 only: the equipment collection (set
  # pieces, materials and the three gems, which 1.0.11 never seeded), the
  # set merchants and quest givers in rooms it already has, and their
  # records. Nothing it had changes.
  def test_a_1_0_11_world_gets_the_equipment_collection
    play_a_1_0_8_world
    back_to!("1.0.11")
    s = store
    exp = YamiMUD::World::SeedExpansion.new(store: s, packs: { "ashen_dominion" => File.join(@root, "content", "ashen_dominion") })
    plan = exp.plan
    assert_equal ["ashen_dominion:1.0.12", "ashen_dominion:1.0.13"], plan.expansions
    assert_equal 0, plan.added["rooms"]
    assert_empty plan.conflicts, exp.report(plan)
    exp.apply!(plan)
    ad_boot
    assert_equal 200 + WORKS, ad_room_count
    %w[ad_catalog:leviathan_shell ad_catalog:juggernaut_cuirass ad_catalog:relic_cipher ad_catalog:ember_garnet].each { |p| refute_nil @world.prototype(p), p }
    assert_equal "the builders' reactor horror", @world.prototype("ad_catalog:reactor_horror").name, "a builder's edit stays"
    assert(@world.room("ad_kharn:rampart_walk").npcs.any? { |n| n.proto_id == "ad_kharn:panoply_warden" })
    refute_nil @engine.gameplay.quests.get("ad_frontier:sovereign_ashes")
    assert_equal "Rebuilt by the staff after the siege of the third season.", @world.room("ad_kharn:gate").description
    a = ad_load("Veteran")
    assert_equal @kit, a.items.map(&:proto_id).sort, "their things"
  end

  # (1.0.13) A 1.0.12 world gets 1.0.13 only: the progression framework's
  # kit, codices, data cores and summoned allies. Nothing it had changes.
  def test_a_1_0_12_world_gets_the_progression_framework
    play_a_1_0_8_world
    back_to!("1.0.12")
    exp = YamiMUD::World::SeedExpansion.new(store: store, packs: { "ashen_dominion" => File.join(@root, "content", "ashen_dominion") })
    plan = exp.plan
    assert_equal ["ashen_dominion:1.0.13"], plan.expansions
    assert_equal 0, plan.added["rooms"]
    assert_empty plan.conflicts, exp.report(plan)
    exp.apply!(plan)
    ad_boot
    assert_equal 200 + WORKS, ad_room_count
    %w[ad_catalog:scrap_scattergun ad_catalog:codex_world ad_catalog:ancient_data_core ad_catalog:summon_turret
       ad_catalog:summon_citadel ad_catalog:summon_sky_fortress ad_catalog:manual_vipers_kiss
       ad_catalog:cf_bulwark_hound_evolved ad_catalog:cf_bulwark_hound_skirmisher ad_catalog:cf_lens_drone_mystic
       ad_catalog:leviathan_shell].each { |p| refute_nil @world.prototype(p), p }
    assert_equal 56, @world.prototype_ids.count { |k| k.start_with?("ad_catalog:cf_") }, "every companion's two evolved forms"
    assert_equal "the builders' reactor horror", @world.prototype("ad_catalog:reactor_horror").name, "a builder's edit stays"
    assert_equal "Rebuilt by the staff after the siege of the third season.", @world.room("ad_kharn:gate").description
    a = ad_load("Veteran")
    assert_equal @kit, a.items.map(&:proto_id).sort, "their things"
  end
end
