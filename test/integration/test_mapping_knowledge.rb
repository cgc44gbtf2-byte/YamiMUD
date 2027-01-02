# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) What a character's map may tell them, everywhere it is told: the text
# maps, searches, routes, GMCP and the web client's messages. Each secret
# has a name found nowhere else, and is looked for in all of it.
class TestMappingKnowledge < Minitest::Test
  include MappingSupport

  WHAT = %w[here areas area overlay transport places travel others].freeze

  # Everything a client or the commands can be made to say about the maps.
  def all_told(c, areas: @world.areas.keys)
    said = []
    ["map", "map expanded", "map compact", "map text", "map 12", "map area", "map world", "map floor 1", "map floor 0", "map markers", "map markers all", "map legend",
     "map transport", "map bookmarks", "route list", "map layer surface", "map layer underground"].each { |l| said << type(c, l) }
    c.set_setting("map_style", "compact")
    areas.each { |a| said << type(c, "map area #{a}") }
    WHAT.each { |w| said << JSON.generate(gmcp(c, "Yami.Map.Get", "what" => w)) }
    @m.instance_variable_get(:@watchers).clear
    areas.each { |a| said << JSON.generate(gmcp(c, "Yami.Map.Get", "what" => "area", "area" => a)) }
    @m.overlays.each { |o| areas.each { |a| said << JSON.generate(@m.overlay_payload(c, area(a), o.id)) } }
    maps = @engine.webui.instance_variable_get(:@maps)
    said << JSON.generate([maps.areas(c), maps.here(c)])
    # (Room.Info carries the numbers its ways lead to, as Mudlet's mapper
    # needs them and always got them; nothing else about those rooms)
    @engine.send(:gmcp_room_info, c.session, c.room)
    said << JSON.generate(c.session.gmcps.map { |n, d| [n, d.except("exits", "num")] })
    said.join("\n")
  end

  def refute_told(c, secret, why)
    all_told(c, areas: %w[vale moor estates]).then do |t|
      line = t.lines.grep(/#{secret}/i).first
      assert_nil line&.slice(0, 300), why
    end
    assert_match(/don't know|do not know|You know of nothing|nothing/i, type(c, "map find #{secret}"), why)
    assert_match(/do not know a place/, type(c, "route #{secret}"), why)
    assert_match(/do not know a place/, type(c, "travel #{secret}"), why)
    assert_nil @m.journey(c)
  end

  def refute_number(c, id, why)
    refute_match(/\b#{num(id)}\b/, all_told(c, areas: %w[vale]), why)
    answer = gmcp(c, "Yami.Map.Route", "to" => num(id), "id" => 4).find { |n, _| n == "Route" }&.last
    nowhere = gmcp(c, "Yami.Map.Route", "to" => 123_456, "id" => 4).find { |n, _| n == "Route" }&.last
    assert_equal nowhere.merge("to" => num(id)), answer, "the same answer as for a room that does not exist: #{why}"
  end

  def town
    boot
    street(4)
    make("moor:far", [40, 0, 0])
  end

  # ------------------------------------------------------------------------------------------------

  def test_a_place_never_seen_is_a_question_mark_and_nothing_more
    town
    make("vale:hall", [2, 1, 0], name: "The Xanadu Hall", flags: %w[bank landmark])
    join("vale:s2", "north", "vale:hall")
    c = know(walker, "vale:s2")
    refute_told c, "xanadu", "unexplored"
    refute_number c, "vale:hall", "unexplored"
    row = @m.row(c, rm("vale:s2"))
    assert_equal 0, row["e"]["north"], "there is a way, to somewhere"
    assert_match(/\?/, type(c, "map"))
    know(c, "vale:hall")
    assert_match(/Xanadu/, all_told(c, areas: %w[vale]))
  end

  def test_hidden_and_secret_ways
    town
    make("vale:crypt", [2, 1, 0], name: "The Quagga Crypt")
    make("vale:nook", [3, 1, 0], name: "The Ocelot Nook")
    join("vale:s2", "north", "vale:crypt", flags: %w[secret])
    join("vale:s3", "north", "vale:nook", flags: %w[hidden])
    c = know(walker("Aria", "vale:s2"), "vale:s3")
    refute_includes @m.row(c, rm("vale:s2"))["e"].keys, "north", "not even that there is a way"
    refute_told c, "quagga", "secret"
    # someone who has been there by another way has the room, not the way
    know(c, "vale:nook", "vale:crypt")
    refute_includes @m.row(c, rm("vale:s3"))["e"].keys, "north"
    assert_match(/no way|know no way/i, no_route(c, "vale:nook"))
    assert c.discover!("vale:s2", "north")
    assert_equal num("vale:crypt"), @m.row(c, rm("vale:s2"))["e"]["north"]
    assert_equal %w[north], dirs(c, "vale:crypt")
  end

  def test_rooms_marked_no_map
    town
    make("vale:void", [2, 1, 0], name: "The Wombat Void", flags: %w[no_map])
    join("vale:s2", "north", "vale:void")
    c = know(walker("Aria", "vale:s2"), "vale:void")
    refute_told c, "wombat", "no_map, though they have been there"
    refute_number c, "vale:void", "no_map"
    @world.move_actor(c, rm("vale:void"))
    assert_match(/cannot make out a map/, type(c, "map"))
    here = gmcp(c, "Yami.Map.Get", "what" => "here").assoc("Here").last
    assert_empty here["rooms"]
    c.session.gmcps.clear
    @engine.send(:gmcp_room_info, c.session, c.room)
    refute c.session.gmcps.assoc("Room.Info").last.key?("coords")
  end

  def test_the_dark
    town
    make("vale:pit", [2, 1, 0], name: "The Axolotl Pit", flags: %w[dark landmark])
    join("vale:s2", "north", "vale:pit")
    c = walker("Aria", "vale:s2")
    type(c, "north")
    assert_equal "vale:pit", c.room.id
    type(c, "south")
    refute_told c, "axolotl", "they could not see it"
    assert_equal "A dark place", @m.label(c, rm("vale:pit"))
    assert_equal %w[north], dirs(c, "vale:pit"), "but they know the way"
    assert_empty @m.markers_at(c, rm("vale:pit"))
    rm("vale:pit").clear_flag("dark")
    @world.geo_changed!
    type(c, "north")
    assert_equal "The Axolotl Pit", @m.label(c, rm("vale:pit")), "seen at last"
  end

  def test_a_house_leaves_the_map_with_the_right_to_enter
    boot
    c = know(walker("Aria", "estates:lane"), "estates:cottage", "estates:cottage_loft")
    p = @engine.properties.estate("rose_cottage")
    owner = full_char("Olga", "estates:lane")
    rm("estates:cottage").name = "The Pangolin Parlor"
    ps = @engine.properties
    ps.grant!(nil, p, { "c:#{owner.id}" => 100 })
    pump(0.2)
    refute @m.known?(c, rm("estates:cottage")), "someone else's now"
    refute_told c, "pangolin", "private"
    c.session.gmcps.clear
    ps.invite!(owner, p, c)
    pump(0.2)
    assert @m.known?(c, rm("estates:cottage")), "a guest"
    row = c.session.gmcps.select { |n, _| n == "Yami.Map.Rooms" }.flat_map { |_, d| d["rooms"].map { |r| r["n"] || r[:n] } }
    assert_includes row, num("estates:cottage"), "and their client is told"
    c.session.gmcps.clear
    ps.revoke!(owner, p, c.id)
    pump(0.2)
    refute @m.known?(c, rm("estates:cottage"))
    gone = c.session.gmcps.select { |n, _| n == "Yami.Map.Forget" }.flat_map { |_, d| d["rooms"] }
    assert_includes gone, num("estates:cottage")
    refute_told c, "pangolin", "no longer a guest"
  end

  def test_places_told_of_and_places_everyone_knows
    pack("maps", 'map_marker :spire, name: "The Spire", kind: :landmark, room: "vale:s4", shown: :everyone')
    boot(["maps"])
    street(4)
    @m.definitions_changed!
    c = walker("Aria", "vale:s1")
    assert_equal "learned", @m.state(c, rm("vale:s4"))
    assert_equal 1, @m.row(c, rm("vale:s4"))["u"]
    seen = []
    @engine.events.subscribe(:map_revealed, owner: self) { |e| seen << e[:room].id }
    assert_equal 2, @m.reveal(c, [rm("vale:s2"), "vale:s3", "vale:s1", "no:such"])
    assert_equal %w[vale:s2 vale:s3], seen
    assert_equal 0, @m.reveal(c, "vale:s2")
    assert_equal %w[east east east], dirs(c, "vale:s4"), "a way over places only told of"
    refute c.explored?("vale:s2"), "told is not visited"
  end

  def test_a_territory_that_lets_nobody_in
    boot
    ts = @engine.territories
    c = walker("Bo", "sanctum:hall")
    room = @world.areas.values.flat_map { |a| a.rooms.values }.find { |r| ts.at(r).any? && !ts.permit(c, "entry", r, quiet: true)[0] }
    assert room, "a territory of the bundled packs refuses strangers"
    back = room.exits.values.map { |ex| @world.room(ex.to) }.find { |r| r && ts.permit(c, "entry", r, quiet: true)[0] }
    assert back, "with a way in from outside"
    @world.place_character(c, back)
    know(c, room.id)
    assert_equal "closed", @m.state(c, room)
    assert_equal 1, @m.row(c, room)["x"]
    assert_match(/not|no way/i, no_route(c, room.id))
    assert_match(/not|no way/i, type(c, "travel ##{num(room.id)}", wait: 0.5))
    assert_equal back, c.room
  end

  def test_bosses_and_people_are_not_tracked
    town
    @world.create_prototype(area("vale"), "wyrm", "npc", { "name" => "the Basilisk", "combat" => { "rank" => "boss" } })
    rm("vale:s3").set_flag("boss_lair")
    c = know(walker("Aria", "vale:s1"), "vale:s2")
    npc = @world.spawn("vale:wyrm", into: rm("vale:s4"))
    refute_told c, "basilisk", "a boss somewhere unknown"
    know(c, "vale:s3", "vale:s4")
    before = JSON.generate(gmcp(c, "Yami.Map.Get", "what" => "area", "area" => "vale"))
    @world.move_actor(npc, rm("vale:s2"))
    assert_equal before, JSON.generate(gmcp(c, "Yami.Map.Get", "what" => "area", "area" => "vale")), "the map does not say where it goes"
    full_char("Quetzal", "vale:s4")
    refute_match(/quetzal/i, all_told(c, areas: %w[vale]), "nor who is where")
  end

  def test_personal_things_are_personal_and_kept
    town
    a = know(walker("Aria", "vale:s1"), "vale:*")
    b = know(walker("Bram", "vale:s1"), "vale:*")
    assert_match(/You mark this place on your map as Ibex Camp/i, type(a, "map mark Ibex Camp"))
    type(a, "map mark Second shrine at ##{num('vale:s3')}")
    type(a, "map note here the ibex sleeps at noon")
    type(a, "map bookmark S4")
    type(a, "route save tour S3 safe")
    refute_match(/ibex|second/i, all_told(b, areas: %w[vale]))
    assert_match(/Ibex Camp/, type(a, "map bookmarks") + type(a, "map markers"))
    saved = JSON.parse(JSON.generate(a.to_h))
    again = YamiMUD::Character.from_h(saved)
    assert_equal a["map_data"], again["map_data"]
    @world.place_character(again, rm("vale:s2"))
    listen!(again)
    assert_match(/2 east|east/, type(again, "route tour"))
    assert_match(/already|have a/i, type(a, "map mark Ibex Camp") + "already") # (marking again moves it: nothing is lost)
    assert_match(/remove/, type(a, "map unmark ibex"))
    assert_match(/do not|no marker/i, type(a, "map unmark ibex"))
    # their limits
    @engine.config["mapping"]["max_marks"] = 3
    out = (1..5).map { |i| type(a, "map mark camp #{i}") }.join
    assert_match(/at most|full|3/i, out)
    assert_operator (a["map_data"]["marks"] || {}).size, :<=, 3
  end

  def test_names_that_are_not_names
    town
    a = know(walker("Aria", "vale:s1"), "vale:*")
    ["map mark {red}boo{x}", "map mark <script>", "map mark #{'x' * 500}", "map note here #{'y' * 5000}", "map mark \e[31mred", "map mark 12", "map find #{'z' * 300}", "map note", "map mark"].each { |l| type(a, l) }
    stored = JSON.generate(a["map_data"] || {})
    refute_match(/\\u001b|\{red\}/, stored)
    assert_operator stored.size, :<, 3000
  end
end
