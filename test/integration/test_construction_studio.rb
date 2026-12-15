# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# The Studio's Construction workspace: who may read, who may change, what
# is audited, definitions through records and the geography draft, the
# blueprint preview, structures on the map, and every view in the real
# front end (studio.js in the harness).
class TestConstructionStudio < Minitest::Test
  include IntegrationHelpers
  include StudioFrontHelpers

  PACKS = %w[example worldkit rpg resources equipment economy property warfare construction].freeze

  # Runs on the engine's loop (the game's own thread) and returns the result.
  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  # Ivy has a cottage on the North Lot and a workshop half built at the Works.
  def cboot
    boot_studio(PACKS)
    on_loop do
      s = @engine.construction
      w = @engine.world
      c = YamiMUD::Character.new(account_name: "ivy", id: "c-ivy", name: "Ivy")
      w.place_character(c, w.room("reach:north_lot"))
      { "reach:timber" => 60, "reach:stone" => 20, "reach:fittings" => 12, "reach:hammer" => 1 }.each { |ref, n| n.times { w.spawn(ref, into: c) } }
      @engine.economy.issue(to: c, cur: @engine.economy.default_currency(nil), amount: 100, source: "test", force: true)
      p = s.plan!(c, s.defs.blueprint("cottage"), c.room, dir: "north")
      s.admin_complete!("test", p)
      w.move_actor(c, w.room("reach:works"))
      q = s.plan!(c, s.defs.blueprint("workshop"), c.room, dir: "south")
      s.start!(c, q)
      s.contribute!(c, q, proto: "reach:timber", qty: 3)
      [p["result"], q["id"]]
    end
  end

  def cn(path, params = {}) = http(:get, "/api/construction/#{path}#{params.empty? ? '' : "?#{URI.encode_www_form(params)}"}")
  def admin(body) = http(:post, "/api/construction/admin", body)

  def test_builders_read_and_admins_change_with_an_audit
    sid, pid = cboot
    login("Bob")
    d = ok(cn("defs"))
    assert d["enabled"]
    assert_equal false, d["can_edit"]
    assert_includes d["live"]["construction_blueprint"].map { |x| x["id"] }, "cottage"
    assert_includes d["functions"], "production"
    # a builder with no area of their own sees nothing of the players' structures
    o = ok(cn("overview"))
    assert_equal [[], [], 2], [o["structures"], o["projects"], o["hidden"]]
    assert_equal [], o["pending_texts"]
    assert_equal 404, cn("structure", id: sid)[0], "nor one by its id"
    assert_equal 404, cn("project", id: pid)[0]
    on_loop { @engine.world.areas["reach"].builders << "bob" }
    o = ok(cn("overview"))
    assert_equal [[sid], [pid]], [o["structures"].map { |x| x["id"] }, o["projects"].map { |x| x["id"] }]
    assert_equal ["Cottage", "Ivy", "The North Lot", 3], o["structures"].first.values_at("name", "owner_name", "site_name", "rooms")
    st = ok(cn("structure", id: sid))
    assert_equal 3, st["room_list"].size
    assert_equal %w[enter use storage collect build manage demolish], st["roles_text"]["owner"]
    assert_equal [], st["audit"], "the audit is for admins"
    pr = ok(cn("project", id: pid))
    assert_equal [{ "reach:timber" => 3, "reach:fittings" => 2 }, "Small Workshop"], [pr["needs"], pr["name"]]
    assert_empty ok(cn("validate"))["problems"].select { |x| x["level"] == "error" }
    assert_equal 403, cn("audit")[0]
    [{ "action" => "remove", "structure" => sid }, { "action" => "complete", "project" => pid }, { "action" => "cancel", "project" => pid },
     { "action" => "owner", "structure" => sid, "owner" => "c:c-bob" }, { "action" => "durability", "structure" => sid, "value" => 1 },
     { "action" => "protect", "structure" => sid }, { "action" => "tick" }].each do |body|
      assert_equal 403, admin(body)[0], body["action"]
    end
    assert_equal [1, "active", "c:c-ivy"], on_loop { s = @engine.construction; [s.structures.size, s.project(pid)["status"], s.structure(sid)["owner"]] }, "nothing changed"

    login("Owner")
    ok(admin({ "action" => "protect", "structure" => sid }))
    ok(admin({ "action" => "durability", "structure" => sid, "value" => 100 }))
    assert_equal 422, admin({ "action" => "durability", "structure" => sid, "value" => "lots" })[0]
    assert_equal 422, admin({ "action" => "owner", "structure" => sid, "owner" => "nobody" })[0]
    assert_equal 404, admin({ "action" => "remove", "structure" => "s999" })[0]
    assert_equal 422, admin({ "action" => "explode" })[0]
    ok(admin({ "action" => "owner", "structure" => sid, "owner" => "gov:reach" }))
    ok(admin({ "action" => "complete", "project" => pid }))
    assert_equal [100, "gov:reach", true, "completed"],
                 on_loop { s = @engine.construction; x = s.structure(sid); [x["durability"], x["owner"], x["protected"], s.project(pid)["status"]] }
    ok(admin({ "action" => "remove", "structure" => sid }))
    assert_nil on_loop { @engine.construction.structure(sid) }
    log = ok(cn("audit"))["log"]
    %w[structure_protected structure_durability structure_owner project_forced structure_removed].each { |e| assert_includes log.map { |x| x["event"] }, e }
    assert(log.select { |e| %w[structure_protected structure_durability structure_owner project_forced structure_removed].include?(e["event"]) }
              .reject { |e| e["by"] == "test" }.map { |e| e["by"] }.then { |by| by.size == 5 && by.uniq == ["Studio:Owner"] }, "every change says who made it")
  end

  def test_definitions_go_through_records_and_the_geography_draft
    cboot
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "construction_blueprint", "where" => "global", "id" => "shed",
                                           "data" => { "name" => "Shed", "category" => "industrial", "materials" => { "reach:timber" => 3 },
                                                       "rooms" => [{ "key" => "shed", "name" => "A Shed", "exits" => {} }] } }))
    [{ "kind" => "castle" }, { "rooms" => [{ "key" => "a", "name" => "A", "exits" => { "north" => "nowhere" } }] },
     { "materials" => { "timber" => 2 } }, { "functions" => { "production" => { "item" => "grain" } } },
     { "warfare" => { "capture" => "plunder" } }, { "surprise" => true }].each_with_index do |data, i|
      code, err = http(:post, "/api/record/create", { "type" => "construction_blueprint", "where" => "global", "id" => "bad#{i}",
                                                      "data" => { "name" => "Bad", "rooms" => [{ "key" => "r", "name" => "R" }] }.merge(data) })
      assert_equal 422, code, "the record form checks construction's own rules (#{data.keys.first}): #{err}"
    end
    d = ok(cn("defs"))
    assert d["draft"], "the change is in the geography draft"
    assert_includes d["draft"]["construction_blueprint"].map { |x| x["id"] }, "shed"
    refute_includes d["live"]["construction_blueprint"].map { |x| x["id"] }, "shed", "not live until published"
    refute on_loop { @engine.construction.defs.blueprint("shed") }
    assert_equal 404, cn("preview", blueprint: "shed")[0]
    pv = ok(cn("preview", blueprint: "shed", draft: 1))
    assert_equal [1, { "count" => 3, "name" => "a length of timber", "exists" => true }], [pv["rooms"].size, pv["materials"]["reach:timber"]]
    assert on_loop { @engine.construction.defs.blueprint("cottage") && !@engine.construction.defs.blueprint("shed") }, "a preview changes nothing"
    # a preview of a live blueprint: its rooms laid out, its cost in all, its upgrade path
    pv = ok(cn("preview", blueprint: "cottage"))
    assert_equal({ "hall" => [0, 0, 0], "kitchen" => [0, 1, 0], "loft" => [0, 0, 1] }, pv["rooms"].to_h { |r| [r["key"], r["coords"]] })
    assert_equal [6, 15.0, 120.0], pv.values_at("stages", "money", "seconds")
    assert_equal "Reinforced Shelter", ok(cn("preview", blueprint: "shelter"))["upgrade_path"].first["name"]
    login("Bob")
    assert_equal 403, http(:post, "/api/record/create", { "type" => "construction_blueprint", "where" => "global", "id" => "bobs",
                                                          "data" => { "name" => "Bob's", "rooms" => [{ "key" => "r", "name" => "R" }] } })[0]
  end

  def test_structures_are_on_the_map
    sid, pid = cboot
    login("Owner")
    m = ok(http(:get, "/api/map?area=reach&overlays=1"))
    rooms = m["rooms"].to_h { |r| [r["id"], r] }
    hall = rooms["reach:#{sid}_hall"]
    assert hall, "a room players built is a room of the area"
    assert_equal({ "id" => sid, "name" => "Cottage", "state" => "standing" }, hall["overlay"]["structure"])
    assert_equal [1, 2], [hall["x"], hall["y"]], "at its place"
    assert_equal [{ "id" => sid, "name" => "Cottage", "kind" => "building", "state" => "standing" }], rooms["reach:north_lot"]["overlay"]["built"]
    assert_equal [{ "id" => pid, "name" => "Small Workshop", "status" => "active" }], rooms["reach:works"]["overlay"]["projects"]
    plain = ok(http(:get, "/api/map?area=reach"))["rooms"].find { |r| r["id"] == "reach:north_lot" }
    assert_nil plain["overlay"]
  end

  def test_every_view_renders_in_the_real_front_end
    sid, pid = cboot
    login("Owner")
    steps = %w[structures projects blueprints definitions validation audit].map do |v|
      { "name" => v, "wait" => 900, "code" => "S.cnView = '#{v}'; await viewConstruction();" }
    end
    r = front(steps + [{ "name" => "structure", "wait" => 900, "code" => "await cnStructure(#{sid.to_json}, await get('/api/construction/overview'));" },
                       { "name" => "project", "wait" => 900, "code" => "closeModal(); await cnProject(#{pid.to_json}, await get('/api/construction/overview'));" },
                       { "name" => "nav", "wait" => 300, "code" => "closeModal(); renderNav();" }])
    assert_match(/Cottage.*Ivy.*The North Lot/m, step(r, "structures")["view"])
    assert_match(/Small Workshop.*active/m, step(r, "projects")["view"])
    assert_match(/Rooms and exits it makes/, step(r, "blueprints")["view"])
    assert_match(/blueprint \(\d+\).*zone \(7\)/m, step(r, "definitions")["view"])
    assert_match(/No problems|construction_policy/, step(r, "validation")["view"])
    assert_match(/project_planned/, step(r, "audit")["view"])
    assert_match(/Rooms and exits.*Permissions.*owner/m, step(r, "structure")["modal"])
    assert_match(/Stages.*Contributions.*Ivy/m, step(r, "project")["modal"])
    assert_match(/Organizations and warfare.*Construction/m, step(r, "nav")["nav"])
  end
end
