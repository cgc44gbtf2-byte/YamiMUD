# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) Yami.Map: what a client may ask, how much of it, what it gets, and
# what becomes of nonsense. (What it must never get: test_mapping_knowledge.)
class TestMappingGmcp < Minitest::Test
  include MappingSupport

  def town(n = 6)
    boot
    street(n)
    know(walker("Aria", "vale:s1"), "vale:*")
  end

  def get(c, what, **o) = gmcp(c, "Yami.Map.Get", { "what" => what }.merge(o.transform_keys(&:to_s)))

  def test_it_is_announced
    boot
    assert(@engine.gmcp_packages.supported.any? { |p| p.start_with?("Yami.Map ") })
    @engine.shutdown!
    boot([], { "mapping" => { "gmcp" => false } })
    refute(@engine.gmcp_packages.supported.any? { |p| p.start_with?("Yami.Map ") })
  end

  def test_rows_say_what_there_is_to_say
    a = town
    r = rm("vale:s2")
    r.set_flag("bank")
    join("vale:s2", "north", make("moor:gate", [2, 1, 0]))
    know(a, "moor:gate")
    @world.unlink(rm("vale:s3"), "west")
    rm("vale:s3").set_attr("map_layer", "underwater")
    @world.geo_changed!
    row = @m.row(a, r)
    assert_equal({ "n" => num(r), "m" => "S2", "c" => [2, 0, 0], "t" => "Default", "s" => ".", "e" => { "west" => num("vale:s1"), "east" => num("vale:s3"), "north" => num("moor:gate") },
                   "f" => %w[bank], "k" => [%w[bank S2]], "w" => %w[east], "a" => { "north" => "moor" } }, row)
    assert_equal "underwater", @m.row(a, rm("vale:s3"))["l"]
    refute @m.row(a, rm("vale:s4")).key?("l"), "only when it differs from its area"
  end

  def test_an_area_comes_in_parts_and_pages
    boot
    (0...450).each { |i| make("big:r#{i}", [i % 30, i / 30, 0]) }
    a = know(walker("Aria", "big:r0"), "big:*")
    parts = get(a, "area", area: "big").select { |n, _| n == "Area" }.map(&:last)
    pump(0.5)
    parts |= a.session.sent("Area")
    assert_equal [200, 200, 50], parts.map { |p| p["rooms"].size }
    assert_equal [[1, 3], [2, 3], [3, 3]], parts.map { |p| [p["part"], p["parts"]] }
    assert_equal 450, parts.flat_map { |p| p["rooms"].map { |r| r["n"] } }.uniq.size
    assert_operator parts.map { |p| JSON.generate(p).bytesize }.max, :<, 60_000
    assert_equal [0, 0, 0], parts[0]["rooms"][0]["o"]
    # someone who knows three rooms gets three
    b = know(walker("Bram", "big:r0"), "big:r1", "big:r30")
    assert_equal 3, get(b, "area", area: "big").assoc("Area").last["rooms"].size
    assert_empty get(b, "area", area: "sanctum"), "an area they do not know: no answer"
  end

  def test_places_travel_and_others
    a = town
    type(a, "map mark Camp")
    assert_equal "Camp", a.session.sent("Places").last["marks"].first["m"]
    a.session.gmcps.clear
    type(a, "travel S6")
    pump(4)
    t = a.session.sent("Travel")
    assert_equal "walking", t.find { |x| x["steps"] }["state"]
    assert_equal 1, t.count { |x| x.key?("steps") }, "the way once, not with each step"
    assert_equal [5, 4, 3, 2, 1], t.filter_map { |x| x["left"] }.uniq.reject(&:zero?)
    assert_equal "none", t.last["state"]
    assert_equal({ "others" => [] }, get(a, "others").assoc("Others").last)
    here = a.session.sent("Here")
    assert_equal 0, here.size, "(cleared by the request)"
  end

  def test_nonsense_and_hostile_requests
    a = town
    b = walker("Zoe", "vale:s1")
    junk = [nil, 1, "x", [], { "what" => nil }, { "what" => { "a" => 1 } }, { "what" => "area", "area" => ["x"] * 1000 }, { "what" => "area", "area" => "vale", "page" => -5 },
            { "what" => "area", "area" => "../../etc/passwd" }, { "what" => "overlay", "overlay" => "x" * 10_000 }, { "what" => "overlay", "overlay" => "terrain", "area" => 7 },
            { "to" => "x" }, { "to" => -1 }, { "to" => 2**80 }, { "to" => num("vale:s3"), "avoid" => "swamp" }, { "to" => num("vale:s3"), "avoid" => [{}] * 100, "mode" => { "x" => 1 } },
            { "to" => num("vale:s3"), "mode" => "scenic" }, { "q" => 5 }, { "q" => "(" * 5000 }, { "q" => "\u0000{red}" }, { "id" => "x" * 9999, "to" => num("vale:s3") }]
    junk.each do |j|
      %w[Yami.Map.Get Yami.Map.Find Yami.Map.Route Yami.Map.Nope yami.map.get Yami.Map.].each do |p|
        @m.instance_variable_get(:@watchers).clear
        a.session.gmcps.clear
        @engine.events.publish(:gmcp, session: a.session, package: p, data: j)
        pump(0.05)
        size = JSON.generate(a.session.gmcps).bytesize
        assert_operator size, :<, 20_000, "#{p} #{j.inspect[0, 80]}"
      end
    end
    assert_equal "vale:s1", a.room.id
    # a session without a character
    s = MapSess.new([], nil, [], nil, [])
    @engine.events.publish(:gmcp, session: s, package: "Yami.Map.Get", data: { "what" => "here" })
    assert_empty s.gmcps
    assert_equal "vale:s1", b.room.id
  end

  def test_too_many_requests_are_dropped
    a = town
    a.session.gmcps.clear
    200.times { @engine.events.publish(:gmcp, session: a.session, package: "Yami.Map.Get", data: { "what" => "areas" }) }
    n = a.session.sent("Areas").size
    assert_operator n, :<=, 21
    assert_operator n, :>=, 10
    assert_operator @m.stats[:refused], :>, 150
    pump(4)
    a.session.gmcps.clear
    @engine.events.publish(:gmcp, session: a.session, package: "Yami.Map.Get", data: { "what" => "areas" })
    assert_equal 1, a.session.sent("Areas").size, "and later it may again"
  end

  def test_only_those_who_asked_for_it
    a = town
    a.session.protocols.gmcp_supports.clear
    a.session.gmcps.clear
    type(a, "east")
    type(a, "map mark Camp")
    assert_empty a.session.gmcps.select { |p, _| p.start_with?("Yami.Map") }
    a.session.protocols.gmcp_supports["yami.map"] = 1
    type(a, "east")
    assert_equal num("vale:s3"), a.session.sent("Here").last["num"]
  end

  # -- a party ---------------------------------------------------------------------------------------

  def test_party_members_see_each_other_if_they_let_them
    a = town(9)
    b = know(walker("Bram", "vale:s4"), "vale:*")
    ps = @engine.parties
    type(a, "party create")
    type(a, "party invite Bram")
    type(b, "party accept")
    assert_equal ps.party_of(a), ps.party_of(b), a.session.text + b.session.text
    row = @m.others_payload(a)["others"].find { |o| o["m"] == "Bram" }
    assert_equal num("vale:s4"), row["n"]
    type(b, "travel S9")
    pump(0.7)
    assert_equal num("vale:s9"), @m.others_payload(a)["others"].find { |o| o["m"] == "Bram" }["to"], "where they are going"
    # a room that is not on Aria's own map
    @world.move_actor(b, make("moor:x"))
    assert_nil(@m.others_payload(a)["others"].find { |o| o["m"] == "Bram" })
    @world.move_actor(b, rm("vale:s2"))
    assert_match(/does not see where you are/, type(b, "map share off"))
    assert_nil(@m.others_payload(a)["others"].find { |o| o["m"] == "Bram" })
    assert_match(/sees where you are/, type(b, "map share on"))
    assert @m.others_payload(a)["others"].find { |o| o["m"] == "Bram" }
    # a marker of Bram's, which he shows them
    type(b, "map mark Cache")
    refute(@m.others_payload(a)["others"].any? { |o| o["m"].include?("Cache") }, "not unless he says so")
    assert_match(/see your marker Cache/, type(b, "map share cache"))
    assert_equal num("vale:s2"), @m.others_payload(a)["others"].find { |o| o["m"] == "Cache (Bram)" }["n"]
    assert_match(/From your party.*Cache.*S2.*Bram/m, type(a, "map markers"))
    assert_match(/Rooms:\s+1\b/, type(a, "route cache"))
    a.explored.delete("vale:s2")
    refute(@m.others_payload(a)["others"].any? { |o| o["m"].include?("Cache") }, "a place she does not know")
    know(a, "vale:s2")
    assert_match(/Only you see/, type(b, "map unshare cache"))
    refute_match(/Cache/, type(a, "map markers"))
    type(b, "map share cache")
    type(b, "party leave")
    refute(@m.others_payload(a)["others"].any? { |o| o["m"].include?("Cache") })
    assert_nil(@m.others_payload(a)["others"].find { |o| o["m"] == "Bram" })
    assert_match(/no party/, type(b, "map share off"))
  end

  # -- eight at once ---------------------------------------------------------------------------------------

  def test_twelve_travelers_at_once
    boot
    street(30)
    people = (1..12).map { |i| know(walker("P#{('a'.ord + i).chr * 3}", "vale:s#{i}"), "vale:*") }
    seen = people.map { |c| steps_of_all(c) }
    people.each_with_index { |c, i| type(c, "travel S#{i.even? ? 30 : 1}", wait: 0.05) }
    pump(30)
    people.each_with_index do |c, i|
      goal = i.even? ? 30 : 1
      assert_equal "vale:s#{goal}", c.room.id, c.name
      want = goal == 1 ? (i + 1).downto(1).to_a : (i + 1..30).to_a
      assert_equal want.map { |k| "vale:s#{k}" }, seen[i], "#{c.name}: every room once, none twice"
    end
    assert_empty @m.instance_variable_get(:@journeys)
  end

  def steps_of_all(c)
    list = [c.room.id]
    @engine.events.subscribe(:actor_entered, owner: "t#{c.name}") { |e| list << e[:room].id if e[:actor].equal?(c) }
    list
  end
end
