# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) What builders and packs say about maps: spaces, layers, markers,
# overlays, services and levels; where they come from; how they are checked;
# how they are saved; and what is drawn from them.
class TestMappingDefinitions < Minitest::Test
  include MappingSupport

  PACK = <<~RUBY
    world_level :sector, after: :galaxy, name: "Sector"
    map_layer :dreamscape, name: "The Dreaming", order: 90, color: "bmagenta"
    map_space :undercity, name: "The Undercity", layer: :subterranean, scale: "10 m", bounds: [-5, -5, -2, 5, 5, 0], floors: { "0" => "Upper tunnels", "-1" => "Drains" }, layers: %w[underwater]
    terrain(:reef) { name "Reef"; symbol "^"; color "cyan"; layer "underwater" }
    map_marker_type :shrine, name: "Shrine", symbol: "s", icon: "x", color: "bwhite", flags: %w[shrine]
    map_overlay :heat, name: "Heat", attribute: :temperature, ranges: [{ from: 0, label: "cool", color: "cyan" }, { from: 30, label: "hot", color: "red" }]
    map_overlay :names, name: "Names" do |room, character|
      room.name.start_with?("S") ? "S" : nil
    end
  RUBY

  def checks(a) = YamiMUD::Mapping::Checks.new(@world, @m.defs).area(a)
  def report(a) = YamiMUD::Building::Validator.new(@engine).validate(a)

  def boot_pack(extra = [], config = {}, source: PACK)
    pack("maps", source)
    boot(["maps", *extra], config)
  end

  # -- definitions ------------------------------------------------------------------------------

  def test_a_pack_declares_them_and_takes_them_with_it
    boot_pack
    assert_equal "The Undercity", @m.space("undercity").name
    assert_equal "Drains", @m.space("undercity").floor_name(-1)
    assert_equal %w[The\ Dreaming 90], [@m.layer("dreamscape").name, @m.layer("dreamscape")["order"].to_s]
    assert_includes @world.geography.levels, "sector"
    assert_equal @world.geography.levels.index("galaxy") + 1, @world.geography.levels.index("sector")
    assert_equal "shrine", @m.defs.flag_types["shrine"]
    make("vale:a", [0, 0, 0], flags: %w[shrine], attrs: { "terrain" => "reef", "temperature" => 35 })
    c = walker("Aria", "vale:a")
    assert_equal "underwater", @m.layer_id(rm("vale:a")), "a terrain's layer"
    assert_equal [%w[shrine A]], @m.markers_at(c, rm("vale:a")).map { |k| [k.kind, k.name] }
    heat = @m.overlay_payload(c, area("vale"), "heat")
    assert_equal [{ "l" => "hot", "c" => "red", "p" => "solid" }], heat["legend"]
    assert_equal({ num("vale:a").to_s => 0 }, heat["rooms"])
    assert_nil @m.overlay_value(c, rm("vale:a"), "names"), "a block may say nothing"
    @engine.loader.unload("maps")
    assert_nil @m.defs.space("undercity")
    refute_includes @world.geography.levels, "sector"
    assert_empty @m.markers_at(c, rm("vale:a"))
    refute(@m.overlays.any? { |o| o.id == "heat" })
  end

  # What docs/MAPPING.md shows can be copied into a pack as it is.
  def test_the_documents_examples_work
    text = File.read(File.join(YamiMUD::ROOT, "docs", "MAPPING.md"), encoding: "utf-8")[/^# Pack DSL\n\n```ruby\n(.*?)^```/m, 1]
    pack("maps", text)
    boot(["maps"], { "game" => { "strict_content" => false } })
    assert_empty @m.problems
    assert_equal "underwater", @world.terrain("reef").layer
    assert_equal 80, @m.defs.space("undercity")["env"]["oxygen"]
    assert_equal %w[tide corruption], @m.overlays.last(2).map(&:id)
    assert_equal ["The River Ferry"], @m.services.map(&:name)
    left = YamiMUD::Mapping::Checks.new(@world, @m.defs).definitions
    assert(left.all? { |_, t| t.include?("does not exist") }, "only its invented rooms are missing: #{left}")
  end

  def test_what_is_wrong_is_refused_with_its_reason
    s = YamiMUD::Mapping::Schema
    bad = lambda do |type, data, why|
      e = assert_raises(YamiMUD::ValidationError) { YamiMUD::Records.check(type, data) }
      assert_match why, e.message, "#{type} #{data}"
    end
    bad.call("map_space", { "bounds" => [1, 2, 3] }, /bounds/)
    bad.call("map_space", { "floors" => { "ground" => "x" } }, /not a floor number/)
    bad.call("map_layer", { "color" => "plaid" }, /color must be one of/)
    bad.call("map_marker_type", { "symbol" => "ab" }, /one printable character/)
    bad.call("map_marker_type", { "symbol" => "é" }, /ASCII/)
    bad.call("map_marker_type", { "icon" => "{" }, /printable/)
    bad.call("map_marker", { "room" => "a:b", "shown" => "nobody" }, /visited or everyone/)
    bad.call("map_overlay", { "attribute" => "luckiness" }, /does not exist/)
    bad.call("transport_service", { "stops" => %w[a:b] }, /at least two rooms/)
    bad.call("transport_service", { "stops" => %w[a:b a:c], "every" => 2 }, /at least 5 seconds/)
    bad.call("transport_service", { "stops" => %w[a:b a:c], "every" => 10, "boarding" => 20 }, /shorter than every/)
    bad.call("transport_service", { "stops" => %w[a:b a:c], "fare" => -1 }, /negative/)
    assert_equal({ "x" => [-1, 4], "y" => [2, 9] }, s.bounds([4, 2, -1, 9]))
  end

  def test_records_of_builders_come_after_packs_and_a_bad_one_harms_nothing
    boot_pack
    make("vale:a", [0, 0, 0])
    area("vale").records["map_space"] = { "undercity" => { "name" => "Below", "layer" => "subterranean" }, "broken" => { "bounds" => "x" } }
    area("vale").records["map_marker"] = { "oak" => { "name" => "The Oak", "kind" => "landmark", "room" => "vale:a" } }
    @m.definitions_changed!
    assert_equal "Below", @m.space("undercity").name
    assert_nil @m.defs.space("broken")
    assert(@m.problems.any? { |p| p.include?("broken") })
    c = walker("Aria", "vale:a")
    assert_equal ["The Oak"], @m.markers_at(c, rm("vale:a")).map(&:name)
  end

  # -- spaces and layers --------------------------------------------------------------------------

  def test_spaces_are_inherited_and_keep_coordinates_apart
    boot_pack
    make("vale:a", [1, 1, 0])
    make("vale:b", [1, 1, 0], attrs: { "map_space" => "undercity" })
    assert_equal rm("vale:a"), @world.room_at(@world.room_space(rm("vale:a")), [1, 1, 0])
    assert_equal rm("vale:b"), @world.room_at("undercity", [1, 1, 0])
    refute(checks(area("vale")).any? { |_, t| t.include?("same coordinates") })
    assert_equal %w[surface subterranean], [@m.layer_id(rm("vale:a")), @m.layer_id(rm("vale:b"))]
    # a zone may say it for all of its areas
    @world.geography.create("deeps", level: "region", name: "The Deeps")
    @world.geography["deeps"].replace_env("map_space" => "undercity")
    area("vale").parent = "deeps"
    @world.geo_changed!
    assert_equal "undercity", @world.room_space(rm("vale:a"))
    assert_equal %w[vale:a vale:b], [checks(area("vale")).find { |_, t| t.include?("same coordinates") }&.last.to_s.scan(/vale:[ab]/).sort].flatten
    area("vale").parent = nil
    @world.geo_changed!
    assert_equal rm("vale:a"), @world.room_at(@world.room_space(rm("vale:a")), [1, 1, 0]), "taken along, and back"
    assert_equal rm("vale:b"), @world.room_at("undercity", [1, 1, 0])
    rm("vale:b").set_attr("map_layer", "underwater")
    @world.geo_changed!
    assert_equal "underwater", @m.layer_id(rm("vale:b")), "the room's own word comes first"
  end

  def test_a_space_has_an_environment_that_its_rooms_can_change
    boot_pack(source: PACK + %(map_space :orbit, name: "Orbit", layer: :orbit, env: { gravity: 0, oxygen: 0, lighting: 5 }\n))
    make("sky:a", [0, 0, 0], attrs: { "map_space" => "orbit" })
    make("sky:hut", [1, 0, 0], attrs: { "map_space" => "orbit", "oxygen" => 100 })
    make("sky:ground", [0, 0, 0])
    assert_equal [0, 0, 5], @world.env(rm("sky:a")).values_at("gravity", "oxygen", "lighting")
    assert_equal [0, 100], @world.env(rm("sky:hut")).values_at("gravity", "oxygen")
    assert_nil @world.env(rm("sky:ground"))["gravity"]
    c = know(walker("Aria", "sky:a"), "sky:*")
    assert_equal "weightless", @m.overlay_payload(c, area("sky"), "gravity")["legend"].first["l"]
    # it changes with the definition
    area("sky").records["map_space"] = { "orbit" => { "name" => "Orbit", "env" => { "gravity" => 1 } } }
    @m.definitions_changed!
    assert_equal 1, @world.env(rm("sky:a"))["gravity"]
    e = assert_raises(YamiMUD::ValidationError) { YamiMUD::Records.check("map_space", { "env" => { "size" => "huge" } }) }
    assert_match(/cannot|not an attribute/, e.message)
    assert_raises(YamiMUD::ValidationError) { YamiMUD::Records.check("map_space", { "env" => { "oxygen" => 500 } }) }
  end

  # -- checks ------------------------------------------------------------------------------------

  def test_errors_warnings_and_notes
    boot_pack
    make("vale:a", [0, 0, 0])
    make("vale:b", [1, 0, 0])
    make("vale:c", [1, 0, 0])
    make("vale:d", [5, 3, 0])
    make("vale:e", [0, 9, 0], attrs: { "map_space" => "undercity" })
    make("vale:f", [0, 0, -2], attrs: { "map_space" => "undercity" })
    make("vale:g", [1, 0, -1], attrs: { "map_space" => "undercity", "map_layer" => "orbit" })
    join("vale:a", "west", "vale:b") # west leads east
    join("vale:a", "north", "vale:d") # crooked
    join("vale:d", "up", "vale:c", back: nil, flags: %w[one_way])
    f = checks(area("vale"))
    say = ->(sev) { f.select { |s, _| s == sev }.map(&:last) }
    assert_match(/vale:e: 0, 9, 0 is outside the bounds/, say.("error").join("\n"))
    assert_match(/vale:g: the map space undercity has no layer 'orbit' \(subterranean, underwater\)/, say.("error").join("\n"))
    assert_equal 2, say.("error").size
    assert_match(/vale:c: same coordinates as vale:b/, say.("warning").join("\n"))
    assert_match(/vale:a west: leads the other way/, say.("warning").join("\n"))
    assert_match(/vale:b east: leads the other way/, say.("warning").join("\n"))
    assert_match(/do not lead exactly where their direction points: vale:a north/, say.("note").join("\n"))
    assert_match(/up or down stay on their floor/, say.("note").join("\n"))
    assert_match(/floor -2 of undercity has no name/, say.("note").join("\n"))
    assert_match(/separate parts/, say.("note").join("\n"))
    # a maze is meant to be one
    area("vale").props["map"] = "irregular"
    refute(checks(area("vale")).any? { |s, t| s == "warning" && t.include?("other way") })
  end

  def test_only_errors_count_as_errors_and_notes_never_fail_strict_checks
    boot_pack
    street(3)
    make("vale:portal_room")
    @world.link(rm("vale:s1"), "portal", rm("vale:portal_room"))
    r = report(area("vale"))
    assert_empty r.errors
    make("vale:store")
    r = report(area("vale"))
    assert(r.warnings.any? { |w| w.include?("vale:store") }, "nothing leads to it")
    rm("vale:store").set_flag("isolated")
    refute(report(area("vale")).warnings.any? { |w| w.include?("vale:store") }, "which is meant")
  end

  def test_a_service_must_go_where_it_says
    boot_pack
    street(3)
    recs = { "ferry" => { "name" => "F", "kind" => "ferry", "stops" => %w[vale:s1 vale:s3 vale:nowhere] } }
    f = YamiMUD::Mapping::Checks.new(@world, @m.defs).record("transport_service", "ferry", YamiMUD::Mapping::Schema.check_record("transport_service", recs["ferry"].dup))
    t = f.map(&:last).join("\n")
    assert_match(/stop vale:nowhere does not exist/, t)
    assert_match(/vale:s1 has no way called 'ferry'/, t)
  end

  # -- saving --------------------------------------------------------------------------------------

  def test_what_is_new_is_saved_beside_what_1_1_3_reads
    boot_pack
    r = make("vale:a", [0, 0, 0], attrs: { "terrain" => "plains", "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 })
    saved = JSON.parse(JSON.generate(r.to_h))
    assert_equal %w[terrain], (saved["attrs"] || {}).keys, "1.1.3 refuses attributes it does not know"
    assert_equal({ "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 }, saved["map"])
    @engine.save_all!
    @engine.shutdown!
    boot(["maps"])
    back = rm("vale:a")
    assert_equal ["undercity", "underwater", 3, "plains"], back.attrs.values_at("map_space", "map_layer", "water_depth", "terrain")
    assert_equal back, @world.room_at("undercity", [0, 0, 0])
  end

  # (1.1.5) A game goes back to 1.1.3, is built on there, and comes forward
  # again. What 1.1.3 does to a document it saves: it leaves out "map",
  # "env_map" and "terrain_layers", which it does not know; props and records
  # it keeps.
  def as_113(doc)
    doc = doc.except("env_map", "terrain_layers")
    doc["zones"] = doc["zones"].map { |z| z.except("env_map") } if doc["zones"]
    doc["rooms"] = doc["rooms"].map { |r| r.except("map") } if doc["rooms"]
    JSON.parse(JSON.generate(doc))
  end

  def attributed
    boot_pack
    a = area("vale")
    a.replace_env({ "gravity" => 0.5, "lighting" => 40 })
    a.dirty = true
    make("vale:a", [0, 0, 0], attrs: { "terrain" => "plains", "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 })
    make("vale:b", [1, 0, 0], attrs: { "oxygen" => 20 })
    make("vale:c", [2, 0, 0], attrs: { "terrain" => "plains" })
    @world.areas["vale"]
  end

  def test_rooms_and_areas_edited_under_1_1_3_keep_their_new_attributes
    old = JSON.parse(JSON.generate(attributed.to_h))
    old = as_113(old)
    refute_match(/"env_map"|"map":/, JSON.generate(old))
    old["rooms"].each { |r| r["description"] = "Written under 1.1.3." }
    old["rooms"][0]["attrs"]["terrain"] = "forest"
    old["rooms"][0]["props"]["note"] = "kept"
    back = YamiMUD::World::Publishing.detached_area(old)
    a, b, c = back.rooms.values_at("vale:a", "vale:b", "vale:c")
    assert_equal({ "terrain" => "forest", "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 }, a.attrs)
    assert_equal "Written under 1.1.3.", a.description
    assert_equal({ "note" => "kept" }, a.props, "nobody sees the copy")
    assert_equal({ "oxygen" => 20 }, b.attrs)
    assert_equal({ "terrain" => "plains" }, c.attrs)
    assert_equal({ "gravity" => 0.5, "lighting" => 40 }, back.env)
    assert_empty back.props
    # and the same through a restart: the file as 1.1.3 left it
    @engine.save_all!
    @engine.shutdown!
    f = Dir[File.join(@root, "**", "world", "areas", "vale.json")].reject { |x| x.include?("/backups/") }.first
    File.write(f, JSON.generate(old))
    boot(["maps"])
    assert_equal 3, rm("vale:a").attrs["water_depth"]
    assert_equal rm("vale:a"), @world.room_at("undercity", [0, 0, 0])
    assert_equal "underwater", @world.env(rm("vale:a"))["map_layer"]
    assert_equal 0.5, @world.env(rm("vale:c"))["gravity"]
    assert_equal "Written under 1.1.3.", rm("vale:b").description
    # once more, saved by this version, everything is where 1.1.4 reads it
    again = JSON.parse(JSON.generate(@world.areas["vale"].to_h))
    assert_equal({ "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 }, again["rooms"][0]["map"])
    assert_equal({ "gravity" => 0.5 }, again["env_map"])
  end

  def test_what_is_taken_away_does_not_come_back_from_the_copy
    doc = JSON.parse(JSON.generate(attributed.to_h))
    # 1.1.4, which knows nothing of the copies, has unset one room's attributes
    doc["rooms"][1].delete("map")
    back = YamiMUD::World::Publishing.detached_area(doc)
    assert_empty back.rooms["vale:b"].attrs
    assert_empty back.rooms["vale:b"].props
    assert_equal 3, back.rooms["vale:a"].attrs["water_depth"]
    # taken away here, the copy goes too
    rm("vale:a").set_attr("water_depth", nil)
    rm("vale:b").set_attr("oxygen", nil)
    doc = as_113(JSON.parse(JSON.generate(@world.areas["vale"].to_h)))
    back = YamiMUD::World::Publishing.detached_area(doc)
    assert_equal({ "terrain" => "plains", "map_space" => "undercity", "map_layer" => "underwater" }, back.rooms["vale:a"].attrs)
    assert_empty back.rooms["vale:b"].attrs
  end

  # The attributes of 1.1.5 are in the copy alone: 1.1.4 refuses a room that
  # has them among its own.
  def test_what_came_with_1_1_5_is_where_1_1_4_keeps_it
    attributed
    r = rm("vale:c")
    r.set_attr("humidity", 80)
    r.set_attr("wind", "west 40")
    rm("vale:a").set_attr("salinity", 35)
    @world.areas["vale"].replace_env({ "gravity" => 0.5, "atmosphere" => "thin" })
    doc = JSON.parse(JSON.generate(@world.areas["vale"].to_h))
    known = %w[terrain climate calendar lighting indoors temperature elevation size capacity visibility cover hazards resources owner] + YamiMUD::Attributes::MAPPING
    doc["rooms"].each { |x| assert_empty ((x["attrs"] || {}).keys + (x["map"] || {}).keys) - known }
    assert_nil doc["rooms"][2]["map"]
    assert_equal({ "gravity" => 0.5 }, doc["env_map"])
    [doc, as_113(doc)].each do |d|
      back = YamiMUD::World::Publishing.detached_area(d)
      assert_equal({ "terrain" => "plains", "humidity" => 80, "wind" => "west 40" }, back.rooms["vale:c"].attrs)
      assert_equal [35, 3], back.rooms["vale:a"].attrs.values_at("salinity", "water_depth")
      assert_equal({ "gravity" => 0.5, "atmosphere" => "thin" }, back.env)
      assert_empty back.props
    end
    # 1.1.4 took the older ones away: only those are gone
    doc["rooms"][0].delete("map")
    back = YamiMUD::World::Publishing.detached_area(doc)
    assert_equal({ "terrain" => "plains", "salinity" => 35 }, back.rooms["vale:a"].attrs)
    # a change of one shows in the comparison of a draft
    one = JSON.parse(JSON.generate(r.to_h))
    r.set_attr("humidity", 81)
    assert_equal %w[environment], YamiMUD::Attributes.changed_fields(one, JSON.parse(JSON.generate(r.to_h)))
  end

  def test_a_spoiled_copy_harms_nothing
    doc = as_113(JSON.parse(JSON.generate(attributed.to_h)))
    doc["rooms"][0]["props"]["map_attrs"] = { "water_depth" => "very", "map_layer" => "underwater", "terrain" => "lava", "bogus" => 1 }
    doc["rooms"][1]["props"]["map_attrs"] = "x"
    back = YamiMUD::World::Publishing.detached_area(doc)
    assert_equal({ "terrain" => "plains", "map_layer" => "underwater" }, back.rooms["vale:a"].attrs)
    assert_empty back.rooms["vale:b"].attrs
  end

  def test_zones_and_terrains_edited_under_1_1_3
    boot_pack
    g = YamiMUD::Geography.new(levels: YamiMUD::Geography::DEFAULT_LEVELS)
    g.load({ "format" => 1, "version" => 3,
             "zones" => [{ "key" => "deep", "level" => "region", "name" => "The Deep", "env" => { "terrain" => "plains" }, "env_map" => { "map_layer" => "underwater", "pressure" => 4 } },
                         { "key" => "high", "level" => "region", "name" => "The High", "env_map" => { "gravity" => 1 } }],
             "terrains" => { "ooze" => { "name" => "Ooze", "symbol" => "%" } }, "terrain_layers" => { "ooze" => "underwater" } })
    assert g.dirty, "saved by 1.1.4: saved again, with the copies"
    doc = JSON.parse(JSON.generate(g.to_h))
    assert_equal({ "ooze" => "underwater" }, doc["terrain_layers"], "1.1.4 reads it there")
    old = as_113(doc)
    old["zones"][0]["description"] = "Written under 1.1.3."
    read = ->(d) { YamiMUD::Geography.new(levels: YamiMUD::Geography::DEFAULT_LEVELS).load(d) }
    back = read.(old)
    z = back.zones["deep"]
    assert_equal [{ "terrain" => "plains", "map_layer" => "underwater", "pressure" => 4 }, "Written under 1.1.3."], [z.env, z.description]
    assert_empty z.props
    assert_equal "underwater", back.terrains["ooze"]["layer"]
    refute back.records.key?("map_attrs")
    refute back.dirty
    # a zone whose attributes 1.1.4 took away
    doc["zones"].find { |x| x["key"] == "high" }.delete("env_map")
    assert_empty read.(doc).zones["high"].env
    # a spoiled copy
    old["records"]["map_attrs"] = "x"
    assert_nil read.(old).terrains["ooze"]["layer"]
  end

  # An update from 1.1.4: its documents have no copies yet. They are written
  # at the next save, and an open draft of the area is still current.
  def test_what_1_1_4_saved_gets_its_copies
    attributed
    @engine.save_all!
    @engine.shutdown!
    f = Dir[File.join(@root, "**", "world", "areas", "vale.json")].reject { |x| x.include?("/backups/") }.first
    doc = JSON.parse(File.read(f))
    doc["props"] = {}
    doc["rooms"].each { |r| r["props"] = {} }
    File.write(f, JSON.generate(doc))
    boot(["maps"])
    assert_equal doc["version"], @world.areas["vale"].def_version, "no change of its definition"
    @engine.save_all!
    @engine.shutdown!
    now = JSON.parse(File.read(f))
    assert_equal({ "oxygen" => 20 }, now["rooms"][1]["props"]["map_attrs"])
    assert_equal doc["rooms"].map { |r| r.except("props") }, now["rooms"].map { |r| r.except("props") }
    assert_equal doc["version"], now["version"]
  end

  def test_zones_can_be_shipped_with_a_pack_once
    pack("maps", PACK)
    File.write(File.join(@root, "content", "maps", "geography.json"),
               JSON.generate("zones" => [{ "key" => "old_world", "level" => "world", "name" => "The Old World" }, { "key" => "the_reach", "level" => "region", "name" => "The Reach", "parent" => "old_world" }]))
    boot(["maps"])
    assert_equal "old_world", @world.geography["the_reach"].parent
    @world.geography["the_reach"].name = "The Far Reach"
    @world.geography.dirty = true if @world.geography.respond_to?(:dirty=)
    @engine.save_all!(full: true)
    @engine.shutdown!
    boot(["maps"])
    assert_equal "The Far Reach", @world.geography["the_reach"].name, "a builder's change is not taken back"
  end

  # -- drawing ----------------------------------------------------------------------------------------

  def test_the_text_map_in_its_styles_and_widths
    boot_pack
    make("vale:a", [0, 0, 0])
    make("vale:b", [1, 0, 0], flags: %w[bank])
    make("vale:c", [2, 0, 0])
    make("vale:d", [0, 1, 0])
    make("vale:e", [0, 0, 1])
    make("moor:x", [-1, 0, 0])
    join("vale:a", "east", "vale:b")
    join("vale:b", "east", "vale:c", back: nil, flags: %w[one_way])
    join("vale:a", "north", "vale:d", flags: %w[door closed])
    join("vale:a", "up", "vale:e")
    join("vale:a", "west", "moor:x")
    c = know(walker("Aria", "vale:a"), "vale:b", "vale:d", "moor:x")
    draw = ->(**o) { YamiMUD::ANSI.strip(YamiMUD::Mapping::Renderer.new(@world, mapping: @m, legend: true, **o).local_map(rm("vale:a"), viewer: c)) }
    t = draw.(style: "expanded")
    assert_match(/=+\[@\^--\[B\]--?>?\[\?\]/, t)
    assert_match(/\+/, t, "a closed door")
    assert_match(/up/, t)
    assert t.ascii_only?
    know(c, "vale:c")
    assert_match(/@-B>/, draw.(style: "compact"), "one way")
    assert_match(/→/, draw.(style: "expanded", unicode: true))
    assert_operator draw.(style: "expanded", width: 24).lines.map { |l| l.chomp.size }.max, :<=, 24
    words = @m.around_text(c, style: "text")
    assert_match(/North: D \(closed door\)/, YamiMUD::ANSI.strip(words))
    assert_match(/East: B \(bank\)/, YamiMUD::ANSI.strip(words))
    assert_match(/West: X \(in Moor\)/, YamiMUD::ANSI.strip(words))
  end

  def test_a_room_that_finds_its_place_taken_is_still_drawn
    boot_pack
    make("vale:a", [0, 0, 0])
    %w[b c d e].each { |k| make("vale:#{k}") }
    join("vale:a", "east", "vale:b", back: nil)
    join("vale:b", "west", "vale:c", back: nil) # not back to a: another room
    join("vale:c", "north", "vale:d", back: nil)
    c = know(walker("Aria", "vale:a"), "vale:b", "vale:c", "vale:d")
    t = YamiMUD::ANSI.strip(YamiMUD::Mapping::Renderer.new(@world, mapping: @m).local_map(rm("vale:a"), viewer: c))
    assert_match(/Not in their true place, for want of room: C/, t)
    assert_equal 4, @m.layout_of(c, area("vale")).pos.size
  end
end
