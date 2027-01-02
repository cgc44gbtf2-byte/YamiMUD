# frozen_string_literal: true

require_relative "support"

# 0.7.0 world building end to end, through real connections.
class TestWorldBuildingIntegration < Minitest::Test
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

  def test_builder_permissions_and_zone_ownership
    start_engine(@root, config)
    a = owner
    b = new_player("Bob", "Bria")
    b.cmd("redit set terrain forest", "Huh?") # players have no building commands
    a.cmd("setrole bob builder", "Bob")
    b.cmd("redit set terrain forest", "not a builder of area 'sanctum'")
    a.cmd("zcreate universe verse - The Verse", "Created universe 'verse'")
    a.cmd("zcreate world terra verse Terra", "Created world 'terra' in verse")
    b.cmd("zcreate continent north terra North", "cannot build in zone terra")
    a.cmd("aedit sanctum set parent terra", "parent = terra")
    a.cmd("zedit terra set owners +bob", "owners = bob")
    b.cmd("redit set terrain forest", "terrain = forest") # zone owner builds in areas inside
    b.cmd("zcreate continent north terra North", "Created continent 'north' in terra")
    b.cmd("zedit north set owners +bria", "owners = bob bria") # owners of an enclosing zone manage owners
    b.cmd("zedit terra set owners +bria", "Only admins or owners of an enclosing zone") # but not of their own top zone
    a.cmd("zlist", /terra world "Terra".*\n.*sanctum area/m)
    # Exits may not lead into areas the builder cannot build (another universe).
    a.cmd("acreate outland The Outland", "Area 'outland' created")
    a.cmd("rcreate outland:gate Gate", "created")
    b.cmd("link portal outland:gate", "cannot link into area 'outland'")
    b.cmd("xedit sanctum:hall/portal create outland:gate", "cannot link into area 'outland'")
    b.cmd("dig portal outland:gate", "cannot link into area 'outland'")
    a.cmd("link portal outland:gate", "Linked") # admins may
    assert_equal "forest", on_loop { @engine.world.env(@engine.world.room("sanctum:hall"))["terrain"] }
  end

  def test_editors_commands_and_menu
    start_engine(@root, config)
    a = owner
    a.cmd("redit set terrain forest", "terrain = forest")
    a.cmd("redit set lighting 30", "lighting = 30")
    a.cmd("redit set flags +sacred", "flags = sacred")
    a.cmd("redit set flags +bogus", "unknown room flags bogus")
    a.cmd("redit set capacity lots", "capacity must be a number")
    a.cmd("xedit east set requires flag:flying", "requires = flag:flying")
    a.cmd("e", "Something prevents you")
    a.cmd("xedit east set requires (flag:flying and player) or flag:clerk", "requires = (flag:flying and player) or flag:clerk")
    a.cmd("xedit east set requires none", "requires = (none)")
    a.cmd("medit crier create", "Created npc prototype sanctum:crier")
    a.cmd(%(medit crier set routine [{"at":"06:00","goto":"sanctum:garden","say":"Morning!"}]), "routine = ")
    a.cmd(%(medit crier set routine [{"at":"noon"}]), "'at' must be an hour")
    a.cmd("sedit bakery create", "Created shop bakery in sanctum")
    a.cmd("sedit bakery set name Bakery", "name = Bakery")
    a.cmd("sedit bakery set markup 1.5", "markup = 1.5")
    a.cmd("sedit bakery set colour red", "No field 'colour'")
    a.cmd("reclist shop", /shop\s+bakery\s+sanctum\s+Bakery/)
    a.cmd("tedit lava create", "Terrain lava created")
    a.cmd("tedit lava set symbol %", "symbol = %")
    a.cmd("tedit forest set symbol x", "defined by content pack worldkit")
    # Menu editor: list, set by number, set by name, leave.
    a.send_line("redit")
    a.expect(/Room sanctum:hall in sanctum.*\n\s+1\) name/m)
    a.cmd("1 The Grand Hall", "name = The Grand Hall")
    a.cmd("cover 15", "cover = 15")
    a.cmd("q", "Leaving the Room sanctum:hall")
    a.cmd("look", "The Grand Hall")
    room = on_loop { @engine.world.room("sanctum:hall") }
    assert_equal 15, room.attrs["cover"]
    assert_equal "sacred", room.flags.to_a.join
  end

  def test_draft_publish_revisions_and_rollback
    start_engine(@root, config)
    a = owner
    a.cmd("draft start sanctum", "Draft of sanctum started")
    a.cmd("redit set name Draft Hall", "name = Draft Hall")
    a.cmd("look", "Hall of Arrival") # the live world is untouched
    a.cmd("redit create The Annex", /Created room (sanctum:r\d+) in sanctum \(draft\)/)
    annex = a.log[/Created room (sanctum:r\d+)/, 1]
    a.cmd("xedit up create #{annex}", "Exit up")
    a.cmd("draft diff", "+ room #{annex} (The Annex)")
    a.cmd("draft validate", "no way back from #{annex}")
    a.cmd("draft publish First draft", "Published sanctum as revision 2")
    a.cmd("look", "Draft Hall")
    a.cmd("revision list", /1 .*baseline.*\n.*2 .*publish.*First draft/m)
    a.cmd("up", "The Annex")
    a.cmd("revision rollback sanctum 1", "rolled back to revision 1")
    assert_includes a.log, "The world shifts around you", "moved out of the removed annex"
    a.cmd("look", "Hall of Arrival")
    a.cmd("revision list", "rollback to revision 1")
    wait_until(5) { File.exist?(File.join(@root, "data", "world", "revisions", "sanctum", "index.json")) }
    index = JSON.parse(File.read(File.join(@root, "data", "world", "revisions", "sanctum", "index.json")))
    assert_equal [1, 2, 3], index["revisions"].map { |r| r["n"] }
    refute File.exist?(File.join(@root, "data", "drafts", "sanctum.json")), "published draft removed"
  end

  def test_publish_refuses_after_live_change_unless_forced
    start_engine(@root, config)
    a = owner
    a.cmd("draft start sanctum", "Draft of sanctum started")
    a.cmd("redit set name From Draft", "name = From Draft")
    a.cmd("draft stop", "Editing the live world")
    a.cmd("redit set name Live Edit", "name = Live Edit")
    a.cmd("draft publish sanctum", "was changed live since this draft began")
    a.cmd("draft publish sanctum force", "Published sanctum")
    a.cmd("look", "From Draft")
  end

  def test_generate_preview_validate_publish
    start_engine(@root, config)
    a = owner
    a.cmd("zcreate universe verse - Verse", "Created")
    a.cmd("generate forest preview width=4 height=3 seed=5", /preview only/)
    assert_includes a.log, "Generated forest (preview)"
    a.cmd("generate city town The Town blocks=1 seed=3 zone=verse", "Generated a draft of town")
    a.cmd("draft validate town", /No problems found|warning/)
    refute_match(/error /, a.log.split("draft validate town").last.to_s)
    a.cmd("draft publish town", "Published town")
    a.cmd("zlist", /verse universe.*\n\s+town area "The Town"/m)
    a.cmd("goto town:x0_y0", "A street")
    a.cmd("map", "@")
    a.cmd("envinfo", "street")
  end

  def test_templates_cloning_and_bulk_edits
    start_engine(@root, config)
    a = owner
    a.cmd("redit set terrain forest", "terrain = forest")
    a.cmd("redit set cover 33", "cover = 33")
    a.cmd("template save woods room", "Template woods (room) saved")
    a.cmd("redit create Thicket", /Created room (sanctum:r\d+)/)
    thicket = a.log[/Created room (sanctum:r\d+) in sanctum\./, 1]
    a.cmd("template apply woods #{thicket}", "Template applied to room #{thicket}")
    assert_equal 33, on_loop { @engine.world.room(thicket).attrs["cover"] }
    a.cmd("clone room sanctum:hall", /Cloned sanctum:hall as (sanctum:r\d+)/)
    a.cmd("bulk where all set terrain plains", /terrain set on [4-9] room/)
    a.cmd("bulk where terrain=plains set flags +noisy", /flags set on [4-9] room/)
    a.cmd("clone area sanctum annexe", "Cloned sanctum into a draft of annexe")
    a.cmd("draft show annexe", /rooms/)
    assert(on_loop { @engine.workspace.draft("annexe").area.rooms.keys.all? { |k| k.start_with?("annexe:") } })
  end

  def test_secret_exits_search_and_timed_travel
    start_engine(@root, config)
    a = owner
    b = new_player("Bob", "Bria")
    a.cmd("xedit east set flags +secret", "flags = secret")
    b.cmd("look", "Exits: [north]")
    refute_match(/east/, b.log.scan(/Exits:.*$/).last, "the secret exit is not listed")
    b.cmd("e", "You can't go that way")
    b.cmd("search", "You discover a way east!")
    b.cmd("look", /Exits: .*east/)
    b.cmd("e", "Walled Garden")
    a.cmd("xedit east set flags -secret", "flags = (none)")
    on_loop { @engine.world.room("sanctum:garden").set_attr("terrain", "mountain") } # travel_time 1, cost 4
    started = Time.now
    a.cmd("e", "You set off east through the mountain")
    a.expect("Walled Garden", timeout: 5)
    assert_operator Time.now - started, :>=, 0.9
  end

  def test_environment_weather_conditions_and_world_events
    start_engine(@root, config)
    a = owner
    a.cmd("aedit set climate temperate", "climate = temperate")
    a.cmd("look", "It is ") # sky line once a climate is set
    a.cmd("envset regions", "area:sanctum")
    a.cmd("envset weather area:sanctum clear", "Weather in area:sanctum is now clear") # the random start may already be a storm
    a.cmd("envset weather area:sanctum storm", "Weather in area:sanctum is now storm")
    assert_includes a.log, "A storm breaks.", "players outdoors in the region are told"
    a.cmd("weather", "A storm rages.")
    a.cmd("envset condition room:sanctum:hall flooded 60", "Condition flooded set")
    a.cmd("xedit east set requires state:!flooded", "requires = state:!flooded")
    a.cmd("e", "Something prevents you")
    a.cmd("envset clear room:sanctum:hall flooded", "cleared")
    a.cmd("e", "Walled Garden")
    a.cmd("w", "Hall of Arrival")
    a.cmd("envset time standard 5 1 1", /Time is now 05:00/)
    a.cmd("aedit set calendar standard", "calendar = standard")
    a.cmd("time", /It is 05:\d\d \(dawn\), \w+day, day 1 of First Month/)
    a.cmd("eedit bell create", "Created event bell")
    a.cmd("eedit bell set schedule hourly", "schedule = hourly")
    a.cmd("eedit bell set action message", "action = message")
    a.cmd("eedit bell set message A bell tolls.", "message = A bell tolls.")
    a.cmd("eedit bell set schedule whenever", "schedule must be")
    a.cmd("wevent", /sanctum\/bell\s+hourly\s+message/)
    a.cmd("wevent fire sanctum/bell", "A bell tolls.")
  end

  def test_npc_routes_routines_and_reactions
    start_engine(@root, config("world" => { "time_scale" => 3600 }))
    a = owner
    a.cmd("medit crier create", "Created npc prototype")
    a.cmd("medit crier set name a town crier", "name = a town crier")
    a.cmd(%(medit crier set route {"rooms":["sanctum:hall","sanctum:garden"],"interval":2}), "route = ")
    a.cmd(%(medit crier set reactions {"weather":{"rain":{"say":"Rain again!"}}}), "reactions = ")
    a.cmd("spawn sanctum:crier", "town crier")
    npc = on_loop { @engine.world.npcs.find { |n| n.proto_id == "sanctum:crier" } }
    wait_until(15) { on_loop { npc.room&.id } == "sanctum:garden" }
    wait_until(15) { on_loop { npc.room&.id } == "sanctum:hall" }
    assert on_loop { npc["routine_state"]["route_i"] }, "route position persisted on the NPC"
    # Reactions: a stationary NPC with the same reactions.
    a.cmd("clone proto sanctum:crier sanctum:watcher", "Cloned")
    a.cmd("medit watcher set route none", "route = (none)")
    a.cmd("spawn sanctum:watcher", "town crier")
    a.cmd("aedit set climate temperate", "climate = temperate")
    on_loop { @engine.environment.weather(@engine.world.room("sanctum:hall")) }
    a.cmd("envset weather area:sanctum clear", "now clear")
    a.cmd("envset weather area:sanctum rain", "now rain")
    assert_match(/says, 'Rain again!'/, a.log)
    a.cmd("medit crier set routine [{\"at\":3,\"say\":\"Three o'clock!\"}]", "routine = ")
    counts = on_loop { @engine.routines.counts }
    assert_equal 1, counts["routed"]
    assert_operator counts["scheduled"], :>=, 1
  end

  def test_world_changes_survive_restart
    start_engine(@root, config)
    a = owner
    a.cmd("zcreate universe verse - Verse", "Created")
    a.cmd("aedit sanctum set parent verse", "parent = verse")
    a.cmd("redit set terrain forest", "terrain = forest")
    a.cmd("redit set coords 3 4 0", "coords = 3 4 0")
    a.cmd("draft start sanctum", "started")
    a.cmd("redit set name Published Hall", "name =")
    a.cmd("draft publish sanctum", "Published sanctum")
    a.cmd("draft start sanctum", "started")
    a.cmd("redit set name Unpublished Hall", "name = Unpublished Hall")
    a.cmd("envset condition area:sanctum misty", "Condition misty set")
    a.cmd("e", "Walled Garden")
    a.cmd("save", "Saved")
    stop_engine
    start_engine(@root, config)
    w = @engine.world
    hall = on_loop { w.room("sanctum:hall") }
    assert_equal "Published Hall", hall.name
    assert_equal "forest", on_loop { w.env(hall)["terrain"] }
    assert_equal [3, 4, 0], hall.coords
    assert_equal "verse", on_loop { w.zone_chain(hall.area).first.key }
    assert_equal "Unpublished Hall", on_loop { @engine.workspace.draft("sanctum").area.rooms["sanctum:hall"].name }
    assert on_loop { @engine.environment.condition?(hall, "misty") }
    assert_equal 2, on_loop { @engine.workspace.revisions("sanctum").size }
    b = login("Alice", "Aria")
    b.cmd("map", "?") # the hall is explored; the garden too; neighbours unexplored show ?
    explored = on_loop { w.character("aria").explored.to_a }
    assert_includes explored, "sanctum:garden"
  end

  def test_gmcp_room_info_carries_terrain_and_coords
    start_engine(@root, config)
    owner.cmd("redit set terrain forest", "terrain = forest")
    owner.cmd("redit set coords 1 2 0", "coords = 1 2 0")
    c = client(mudlet: true)
    c.expect("Account name:")
    c.cmd("Alice", "Password:")
    c.cmd("secret123", "Choice:")
    c.cmd("1", "> ")
    wait_until(5) { c.gmcp.any? { |pkg, _| pkg == "Room.Info" } }
    info = c.gmcp.reverse.find { |pkg, _| pkg == "Room.Info" }.last
    assert_equal "forest", info["terrain"]
    assert_equal [1, 2, 0], info["coords"]
    assert_equal "f", info["symbol"]
    assert_equal "Forest", info["environment"]
  end
end
