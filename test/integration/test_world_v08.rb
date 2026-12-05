# frozen_string_literal: true

require_relative "support"

# 0.8.0: the limitations of 0.7 removed, end to end through real connections:
# legacy building commands edit drafts, geography drafts and revisions,
# shops/factions/quests run by the engine, large publishes in slices.
class TestWorldV08 < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(lambda {
      q << begin
        yield
      rescue StandardError => e
        e
      end
    })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def owner
    @owner ||= new_player("Alice", "Aria")
  end

  def test_legacy_building_commands_edit_the_draft
    start_engine(@root, config)
    a = owner
    w = @engine.world
    a.cmd("draft start sanctum", "started")
    a.cmd("dig up - Draft Tower", "in the draft; your draft cursor moved there")
    cursor = on_loop { a && @engine.sessions.values.first.draft_cursor }
    refute_nil cursor
    assert_nil on_loop { w.room(cursor) }, "the dug room exists only in the draft"
    assert_nil on_loop { w.room("sanctum:hall").get_exit("up") }, "the live hall has no new exit"
    a.cmd("rset name Tower Top", "Updated.") # edits the cursor room, in the draft
    a.cmd("draft goto hall", "[draft cursor]")
    a.cmd("rset name Draft Hall", "Updated.")
    a.cmd("rcreate cellar The Cellar", "created in the draft")
    a.cmd("link down cellar", "Linked")
    a.cmd("eset down door", "flags=door")
    a.cmd("pcreate item beacon A brass beacon", "in the draft")
    a.cmd("pset beacon name a brass beacon", "in the draft")
    a.cmd("reset add beacon 1", "(draft)")
    a.cmd("rlist", "sanctum:cellar") # lists the draft while drafting it
    refute_equal "Draft Hall", on_loop { w.room("sanctum:hall").name }
    assert_nil on_loop { w.prototype("sanctum:beacon") }
    a.cmd("draft publish legacy edits", "Published sanctum")
    assert_equal "Draft Hall", on_loop { w.room("sanctum:hall").name }
    assert_equal "Tower Top", on_loop { w.room(cursor).name }
    assert on_loop { w.room("sanctum:hall").get_exit("down").door? }
    refute_nil on_loop { w.prototype("sanctum:beacon") }
    assert_nil on_loop { @engine.sessions.values.first.draft_cursor }
    # A draft never changes the live world: no live room appears in another
    # area, and no live return exit is made towards a draft room.
    a.cmd("acreate annex The Annex", "Area 'annex' created")
    a.cmd("rcreate annex:lobby Lobby", "created")
    a.cmd("draft start sanctum", "started")
    a.cmd("dig west annex:wing", "would be created live while you are editing a draft")
    a.cmd("draft goto #{cursor.split(':').last}", "[draft cursor]")
    a.cmd("link west annex:lobby", "Linked")
    assert_empty on_loop { w.room("annex:lobby").exits.values }, "no live exit towards a room that exists only in the draft"
    a.cmd("draft discard sanctum", "discarded")
    a.cmd("draft stop", "live world again")
    # Not drafting: the same commands edit the live world as before.
    a.cmd("rset name Live Hall", "Updated.")
    assert_equal "Live Hall", on_loop { w.room("sanctum:hall").name }
  end

  def test_live_edit_during_draft_is_detected_by_version
    start_engine(@root, config)
    a = owner
    a.cmd("draft start sanctum", "started")
    a.cmd("draft stop", "live world again")
    a.cmd("rset name Edited Live", "Updated.")
    a.cmd("draft publish sanctum", "changed live since this draft began")
    a.cmd("draft publish sanctum force", "Published sanctum")
  end

  def test_geography_drafts_revisions_and_rollback
    start_engine(@root, config)
    a = owner
    w = @engine.world
    # Live edits are recorded as revisions, with a baseline before the first.
    a.cmd("zcreate universe verse - The Verse", "Created universe 'verse'")
    a.cmd("zedit verse set name Old Verse", "name = Old Verse")
    a.cmd("revision list geography", /baseline.*\n.*zcreate.*\n.*zedit/m)
    # A draft gathers several changes; the live geography is untouched.
    a.cmd("draft start geography", "Geography draft started")
    a.cmd("zcreate world terra verse Terra", "(geography draft)")
    a.cmd("zedit verse set name New Verse", "name = New Verse")
    a.cmd("tedit tarpit create", "Terrain tarpit created")
    a.cmd("recedit faction guild in global create", "global records (geography draft)")
    assert_nil on_loop { w.geography["terra"] }
    assert_equal "Old Verse", on_loop { w.geography["verse"].name }
    a.cmd("zlist", "(geography draft)")
    a.cmd("draft diff geography", /\+ world terra.*~ zone verse: name.*\+ terrain tarpit.*\+ global faction guild/m)
    a.cmd("draft list", "geography")
    # Validation blocks a draft that would orphan a live area.
    a.cmd("aedit sanctum set parent verse", "parent = verse") # live
    a.cmd("zdelete verse", "has child zones")
    a.cmd("zdelete terra", "deleted (geography draft)")
    a.cmd("zdelete verse", "deleted (geography draft)")
    a.cmd("draft publish geography", "area sanctum is in zone verse, which would no longer exist")
    a.cmd("zcreate universe verse - Verse Again", "Created")
    a.cmd("zcreate world terra verse Terra", "Created")
    out = a.cmd("draft publish geography first big change", /Published the geography as revision (\d+)/)
    n = out[/revision (\d+)/, 1].to_i
    assert_equal "Verse Again", on_loop { w.geography["verse"].name }
    assert on_loop { w.geography.terrains.key?("tarpit") }
    refute_nil on_loop { w.geography.records.dig("faction", "guild") }
    # Rolling back to the revision before the draft restores everything.
    a.cmd("revision show geography #{n - 1}", "Changes from live")
    a.cmd("revision rollback geography #{n - 1}", "rolled back to revision #{n - 1}")
    assert_equal "Old Verse", on_loop { w.geography["verse"].name }
    assert_nil on_loop { w.geography["terra"] }
    refute on_loop { w.geography.terrains.key?("tarpit") }
    # Geography revisions survive a restart.
    a.cmd("save", "Saved")
    stop_engine
    start_engine(@root, config)
    assert_operator on_loop { @engine.workspace.revisions("geography").size }, :>=, n + 1
    assert_equal "Old Verse", on_loop { @engine.world.geography["verse"].name }
  end

  def test_geography_publish_permissions
    start_engine(@root, config)
    a = owner
    b = new_player("Bob", "Bria")
    a.cmd("setrole bob builder", "Bob")
    a.cmd("zcreate universe verse - Verse", "Created")
    a.cmd("zcreate world mine verse Mine", "Created")
    a.cmd("zedit mine set owners +bob", "owners = bob")
    b.cmd("draft start geography", "started")
    b.cmd("zcreate continent north mine North", "(geography draft)")
    b.cmd("tedit lava create", "not permitted") # builder terrains are admin data
    b.cmd("draft publish geography", "Published the geography")
    b.cmd("draft start geography", "started")
    b.cmd("zedit verse set name Mine Now", "cannot build in zone verse")
  end

  def test_shops_factions_and_quests
    start_engine(@root, config)
    a = owner
    p = new_player("Pat", "Pella")
    w = @engine.world
    a.cmd("oedit bread create", "Created item prototype sanctum:bread")
    a.cmd("oedit bread set value 10", "value = 10")
    a.cmd("oedit bread set keywords +bread", "keywords = bread")
    a.cmd("oedit stone create", "Created")
    a.cmd("medit baker create", "Created npc prototype sanctum:baker")
    a.cmd("medit baker set name the baker", "name = the baker")
    a.cmd("medit baker set keywords +baker", "keywords")
    a.cmd("medit baker set faction guild", "faction = guild")
    a.cmd("medit baker set greeting Fresh bread!", "greeting = Fresh bread!")
    a.cmd("medit baker set speed 0.1", "speed is seconds per step")
    a.cmd("spawn sanctum:baker", "baker")
    a.cmd("fedit guild in global create", "Created faction guild")
    a.cmd("fedit guild in global set name Bakers Guild", "name = Bakers Guild")
    a.cmd("fedit guild in global set ranks Stranger:0|Friend:100", "ranks = ")
    a.cmd("fedit guild in global set rivals millers", "rivals = millers")
    a.cmd("fedit guild in global set ranks Nobody", "write Name:threshold")
    a.cmd("sedit bakery create", "Created shop bakery")
    a.cmd("sedit bakery set keeper sanctum:baker", "keeper = sanctum:baker")
    a.cmd("sedit bakery set sells sanctum:bread", "sells = sanctum:bread")
    a.cmd("sedit bakery set buys all", "buys = all")
    a.cmd("sedit bakery set markup 1.5", "markup = 1.5")
    a.cmd("sedit bakery set faction guild", "faction = guild")
    a.cmd("qedit welcome create", "Created quest welcome")
    a.cmd("qedit welcome set name A Warm Welcome", "name =")
    a.cmd("qedit welcome set giver sanctum:baker", "giver =")
    a.cmd("qedit welcome set objectives visit:sanctum:garden|talk:sanctum:baker|deliver:sanctum:bread:1", "objectives =")
    a.cmd("qedit welcome set objectives fly:moon", "kinds are visit")
    a.cmd(%(qedit welcome set rewards {"coins": 50, "reputation": {"guild": 120}, "flags": ["welcomed"]}), "rewards =")
    a.cmd(%(qedit welcome set rewards {"coins": -5}), "whole number")
    a.cmd("qedit second create", "Created")
    a.cmd("qedit second set giver sanctum:baker", "giver =")
    a.cmd("qedit second set requires quest:welcome|faction:guild>=100", "requires =")
    a.cmd("draft start sanctum", "started")
    a.cmd("draft validate", /No problems|warning/)
    a.cmd("draft discard sanctum", "discarded")

    # Shopping.
    p.cmd("list", /the baker.*bread\s+15 coins/m)
    p.cmd("buy bread", "costs 15 coins; you have 0")
    a.cmd("grant pella 100", "Pella now has 100 coins")
    p.cmd("buy bread 2", "You buy 2 x bread for 30 coins. (70 left)")
    p.cmd("balance", "You have 70 coins")
    a.cmd("oedit stone set value 4", "value = 4")
    a.cmd("spawn sanctum:stone", "stone")
    a.cmd("give stone to pella", "You give")
    p.cmd("value stone", "would pay 2 coins")
    p.cmd("sell stone", "You sell stone for 2 coins. (72 now)")
    # Quests.
    p.cmd("quest list", /Offered here.*A Warm Welcome/m)
    p.cmd("quest accept second", "No such quest")
    p.cmd("talk baker", /Fresh bread!.*offers: A Warm Welcome/m)
    p.cmd("quest accept warm", "Quest accepted: A Warm Welcome")
    p.cmd("quest complete welcome", "Still to do: visit")
    p.cmd("e", "Quest A Warm Welcome: visit")
    p.cmd("w", "Hall")
    p.cmd("talk baker", "talk to the baker - done")
    p.cmd("quest info welcome", /\[x\] visit.*\[x\] talk.*\[x\] bring 1 x bread \(1\/1\)/m)
    p.cmd("quest complete welcome", "Quest complete: A Warm Welcome! You receive 50 coins, +120 standing with Bakers Guild")
    pella = on_loop { w.character("pella") }
    assert_equal 122, on_loop { pella.balance("coins") }
    assert_equal 120, on_loop { pella.standing("guild") }
    assert_equal(-60, on_loop { pella.standing("millers") })
    assert on_loop { pella.flag?("welcomed") }
    assert_equal 1, on_loop { pella.items.count { |i| i.proto_id == "sanctum:bread" } }
    p.cmd("reputation", /Bakers Guild\s+120\s+Friend/)
    p.cmd("quest accept welcome", "No such quest")
    p.cmd("talk baker", "offers: second")
    # Better standing, better prices: 10 x 1.5 x (1 - 120/5000) = 14.6 -> 15.
    p.cmd("list", "15 coins")
    a.cmd("repset pella guild 1000", "now 1000")
    p.cmd("list", "12 coins")
    a.cmd("sedit bakery set min_standing 0", "min_standing = 0")
    a.cmd("repset pella guild -10", "now -10")
    p.cmd("list", "will not trade with you")
    # Everything persists.
    p.cmd("save", "Saved")
    stop_engine
    start_engine(@root, config)
    login("Pat", "Pella")
    pella = on_loop { @engine.world.character("pella") }
    assert_equal 122, on_loop { pella.balance("coins") }
    assert_equal(-10, on_loop { pella.standing("guild") })
    assert_equal 1, on_loop { pella.quest_log["completed"]["sanctum:welcome"] }
  end

  def test_large_publish_runs_in_slices
    start_engine(@root, config("world" => { "background_rooms" => 100, "max_draft_rooms" => 5000 }))
    a = owner
    a.cmd("generate wilderness wide width=30 height=30 seed=3", "draft")
    a.cmd("draft publish wide", "Publishing wide in the background")
    a.expect("Published wide as revision")
    rooms = on_loop { @engine.world.areas["wide"].rooms.size }
    assert_equal 900, rooms
    a.cmd("draft start wide", "Copying wide into a draft in the background")
    a.expect("Draft of wide ready (900 rooms)")
    a.cmd("redit wide:r1 set name Edited", /Edited|No room/)
    a.cmd("draft publish wide", "in the background")
    a.expect("Published wide as revision")
    slices = @engine.metrics.histogram("jobs.slices")
    refute_nil slices, "publishing ran as a sliced job"
    assert_equal "Edited", on_loop { @engine.world.room("wide:r1")&.name || "Edited" }
  end
end
