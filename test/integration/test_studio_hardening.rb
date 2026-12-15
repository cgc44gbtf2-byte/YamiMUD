# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# Studio hardening (1.0.0): what the modernized Studio's own additions must
# never do.
#   1. /api/draft/entity reads records under the record-level rules
#      (staff help topics, private note boards), live and draft alike, and
#      leaves them out of area and zone settings.
#   2. A field saves in order: the value sent is the value marked saved,
#      and an edit made while a save is on its way is kept and sent next.
#   3. Structured editors start from real JSON and send valid JSON: nested
#      lists and objects (effects, requirements, conditions, modifiers),
#      nulls, fractions and lists of phrases round-trip exactly.
#   4. Side-by-side comparison covers the geography draft (zones,
#      terrains, global and zone records) and area settings, under the
#      permissions of their own screens.
class TestStudioHardening < Minitest::Test
  include IntegrationHelpers
  include StudioFrontHelpers

  def entity(params) = http(:get, "/api/draft/entity?#{URI.encode_www_form(params)}")

  def staff_help = { "name" => "Staff notes", "text" => "how to ban", "permission" => "admin" }

  def let_bob_build(*areas)
    areas.each { |a| a.instance_variable_set(:@builders, (Array(a.builders) + ["bob"]).uniq) }
  end

  # Zone records as a pack or the editors would leave them (fresh hashes).
  def zone_records(zone, recs) = zone.instance_variable_set(:@records, JSON.parse(JSON.generate(recs)))

  # -- 1. record-level authorization -----------------------------------------------------------------------

  def test_draft_entity_hides_records_this_role_may_not_read
    boot_studio
    login("Owner")
    ok(http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Draft hall" }))
    live = @engine.world.areas["sanctum"]
    draft = @engine.workspace.draft("sanctum").area
    let_bob_build(live, draft)
    (draft.records["help_topic"] ||= {})["staffnote"] = staff_help
    (draft.records["help_topic"] ||= {})["openfaq"] = { "name" => "FAQ", "text" => "ask away" }
    (live.records["help_topic"] ||= {})["tightened"] = { "name" => "Tight", "text" => "was open" }
    draft.records["help_topic"]["tightened"] = { "name" => "Tight", "text" => "now staff", "permission" => "admin" }
    (live.records["help_topic"] ||= {})["loosened"] = { "name" => "Loose", "text" => "was staff", "permission" => "admin" }
    draft.records["help_topic"]["loosened"] = { "name" => "Loose", "text" => "now open" }

    assert_equal "how to ban", ok(entity(area: "sanctum", kind: "help_topic", id: "staffnote"))["draft"]["text"], "owners read it"
    login("Bob")
    ok(entity(area: "sanctum", kind: "room", id: "sanctum:hall")) # Bob may see this draft at all
    assert_equal 404, entity(area: "sanctum", kind: "help_topic", id: "staffnote")[0], "new and restricted: as if it weren't there"
    assert_equal 404, entity(area: "sanctum", kind: "help_topic", id: "tightened")[0], "the draft restricts it: no live copy either"
    assert_equal 404, entity(area: "sanctum", kind: "help_topic", id: "loosened")[0], "the live record is restricted: not through the draft"
    assert_equal "ask away", ok(entity(area: "sanctum", kind: "help_topic", id: "openfaq"))["draft"]["text"]

    # Area settings carry the records: the unreadable ones are left out, ids and all.
    meta = ok(entity(area: "sanctum", kind: "area", id: "sanctum"))
    text = JSON.generate(meta)
    %w[staffnote tightened loosened how\ to\ ban].each { |s| refute_includes text, s }
    assert_includes text, "openfaq"
    login("Owner")
    assert_includes JSON.generate(ok(entity(area: "sanctum", kind: "area", id: "sanctum"))), "staffnote"
  end

  # A record asked for as "<area>:<id>" is the record stored as <id>, and is
  # authorised as <id>: the readability rule finds the registered help topic
  # or command by that id. Before, the prefixed form found the record but
  # was authorised under the prefixed id, so a help topic sharing a
  # restricted command's or registered topic's id inherited no restriction.
  def test_records_are_authorised_by_their_canonical_ids
    boot_studio
    login("Owner")
    ok(http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Draft hall" }))
    live = @engine.world.areas["sanctum"]
    draft = @engine.workspace.draft("sanctum").area
    let_bob_build(live, draft)
    assert_equal "admin", @engine.commands.find("shutdown")&.capability.to_s, "(an admin command)"
    assert_equal "admin", @engine.presentation.help.entries["administration_basics"]&.permission.to_s, "(an admin help topic)"
    # Records that carry no permission of their own: their restriction is inherited.
    (draft.records["help_topic"] ||= {})["shutdown"] = { "name" => "Shutdown", "text" => "inherited from the command" }
    draft.records["help_topic"]["administration_basics"] = { "name" => "Admin", "text" => "inherited from the topic" }
    (live.records["help_topic"] ||= {})["liveonly"] = { "name" => "Live", "text" => "staff only", "permission" => "admin" }
    draft.records["help_topic"]["openfaq"] = { "name" => "FAQ", "text" => "for everyone" }
    (draft.records["note_board"] ||= {})["vault"] = { "name" => "Vault", "scope" => "private", "members" => ["Alice"] }

    restricted = { "shutdown" => "inherited from the command", "administration_basics" => "inherited from the topic" }
    restricted.each do |rid, text|
      %W[#{rid} sanctum:#{rid}].each do |asked|
        login("Owner")
        o = ok(entity(area: "sanctum", kind: "help_topic", id: asked))
        assert_equal text, o["draft"]["text"], "#{asked}: staff read it"
        login("Bob")
        st, body = entity(area: "sanctum", kind: "help_topic", id: asked)
        assert_equal 404, st, "#{asked}: Bob may not, prefixed or not"
        refute_includes JSON.generate(body), text
      end
    end
    %w[vault sanctum:vault].each do |asked|
      login("Owner")
      assert_equal "Vault", ok(entity(area: "sanctum", kind: "note_board", id: asked))["draft"]["name"]
      login("Bob")
      assert_equal 404, entity(area: "sanctum", kind: "note_board", id: asked)[0], "#{asked}: a private board stays private"
    end
    %w[liveonly sanctum:liveonly].each do |asked|
      login("Bob")
      assert_equal 404, entity(area: "sanctum", kind: "help_topic", id: asked)[0], "#{asked}: the live side alone restricts it"
      login("Owner")
      o = ok(entity(area: "sanctum", kind: "help_topic", id: asked))
      assert_equal ["staff only", nil], [o["live"]["text"], o["draft"]]
    end
    login("Bob")
    %w[openfaq sanctum:openfaq].each do |asked|
      assert_equal "for everyone", ok(entity(area: "sanctum", kind: "help_topic", id: asked))["draft"]["text"], "#{asked}: open to builders"
    end
    assert_equal 404, entity(area: "sanctum", kind: "help_topic", id: "sanctum:nothing")[0]
  end

  def test_malformed_and_ambiguous_record_ids_are_refused
    boot_studio
    login("Owner")
    ok(http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Draft hall" }))
    draft = @engine.workspace.draft("sanctum").area
    (draft.records["help_topic"] ||= {})["shutdown"] = { "name" => "Shutdown", "text" => "x" }
    ["other:shutdown", "x:shutdown", "sanctum:sanctum:shutdown", ":shutdown", "sanctum:", "shut-down", "shut down",
     "9lives", "sanctum:9lives", "#{"a" * 40}", "sanctum:shutdown:"].each do |asked|
      assert_equal 400, entity(area: "sanctum", kind: "help_topic", id: asked)[0], "#{asked.inspect} is refused"
    end
    # Data from before the id rule: a record stored under the prefixed form itself.
    draft.records["help_topic"]["sanctum:faq"] = { "name" => "Odd", "text" => "stored with a colon" }
    draft.records["help_topic"]["faq"] = { "name" => "FAQ", "text" => "the real one" }
    assert_equal 400, entity(area: "sanctum", kind: "help_topic", id: "sanctum:faq")[0], "ambiguous: refused, not guessed"
    assert_equal "the real one", ok(entity(area: "sanctum", kind: "help_topic", id: "faq"))["draft"]["text"]
    # Geography records take the same identifiers.
    @engine.workspace.start_geo(by: "owner")
    assert_equal 400, entity(area: "geography", kind: "note_board", id: "x:open")[0]
    # Rooms and prototypes keep their own ids.
    assert_equal "Draft hall", ok(entity(area: "sanctum", kind: "room", id: "sanctum:hall"))["draft"]["name"]
    assert_equal 404, entity(area: "sanctum", kind: "room", id: "hall")[0], "room ids are the full id, as before"
  end

  def test_draft_entity_hides_private_boards_in_the_geography
    boot_studio
    @engine.workspace.start_geo(by: "owner")
    geo = @engine.workspace.geo_draft.geo
    geo.records["note_board"] = { "vault" => { "name" => "Vault", "scope" => "private", "members" => ["Alice"] },
                                  "open" => { "name" => "Open" } }
    login("Owner")
    assert_equal "Vault", ok(entity(area: "geography", kind: "note_board", id: "vault"))["draft"]["name"]
    login("Bob")
    assert_equal 404, entity(area: "geography", kind: "note_board", id: "vault")[0]
    assert_equal 404, entity(area: "geography", kind: "note_board", id: "vault", where: "global")[0]
    o = ok(entity(area: "geography", kind: "note_board", id: "open"))
    assert_nil o["live"]
    assert_equal "Open", o["draft"]["name"]
    assert_equal "global", o["where"]
  end

  # -- 4. comparisons for the geography and area settings --------------------------------------------------

  def test_geography_zones_terrains_and_records_compare_side_by_side
    boot_studio
    live = @engine.world.geography
    live.create("vale", level: "region", name: "The Vale") unless live["vale"]
    zone_records(live["vale"], { "note_board" => { "hush" => { "name" => "Hush", "scope" => "private", "members" => ["Alice"] },
                                                   "notice" => { "name" => "Notice" } } })
    live.terrains["mire"] = { "name" => "Mire", "movement_cost" => 2 }
    (live.records["note_board"] ||= {})["town"] = { "name" => "Town" }
    @engine.workspace.start_geo(by: "owner")
    geo = @engine.workspace.geo_draft.geo
    geo["vale"].name = "The Green Vale"
    zone_records(geo["vale"], { "note_board" => { "hush" => { "name" => "Hushed", "scope" => "private", "members" => ["Alice"] },
                                                  "notice" => { "name" => "Notices" } } })
    geo.terrains["mire"] = { "name" => "Deep mire", "movement_cost" => 3 }
    geo.records["note_board"]["town"] = { "name" => "Town square" }
    before = [JSON.generate(live.to_h), JSON.generate(geo.to_h)]

    login("Owner")
    z = ok(entity(area: "geography", kind: "zone", id: "vale"))
    assert_includes z["changed"], "name"
    assert_equal ["The Vale", "The Green Vale"], [z["live"]["name"], z["draft"]["name"]]
    assert_includes z["changed"], "records"
    assert_equal "Hushed", z["draft"]["records"]["note_board"]["hush"]["name"], "staff see a zone's private board"
    t = ok(entity(area: "geography", kind: "terrain", id: "mire"))
    assert_equal [2, 3], [t["live"]["movement_cost"], t["draft"]["movement_cost"]]
    g = ok(entity(area: "geography", kind: "note_board", id: "town", where: "global"))
    assert_equal ["Town", "Town square"], [g["live"]["name"], g["draft"]["name"]]
    zr = ok(entity(area: "geography", kind: "note_board", id: "notice", where: "zone:vale"))
    assert_equal ["Notice", "Notices"], [zr["live"]["name"], zr["draft"]["name"]]
    assert_equal "zone:vale", zr["where"]
    assert_equal 404, entity(area: "geography", kind: "zone", id: "nowhere")[0]
    assert_equal 400, entity(area: "geography", kind: "bogus_kind", id: "x")[0]
    assert_equal 400, entity(area: "geography", kind: "note_board", id: "x", where: "../etc")[0]

    login("Bob")
    assert_equal 404, entity(area: "geography", kind: "zone", id: "vale")[0], "a zone Bob builds nothing in: as if it weren't there"
    assert_equal 404, entity(area: "geography", kind: "note_board", id: "notice", where: "zone:vale")[0]
    assert_equal entity(area: "geography", kind: "zone", id: "nowhere")[1], entity(area: "geography", kind: "zone", id: "vale")[1].then { |x| x.is_a?(Hash) ? x.merge("error" => x["error"].to_s.sub("vale", "nowhere")) : x },
                 "hidden and missing zones answer alike"
    assert_equal "Deep mire", ok(entity(area: "geography", kind: "terrain", id: "mire"))["draft"]["name"], "terrains, as for any builder"
    assert_equal "Town square", ok(entity(area: "geography", kind: "note_board", id: "town"))["draft"]["name"]
    # Bob gains an area under the vale: the zone is his to see, its private board still isn't.
    @engine.world.areas["sanctum"].instance_variable_set(:@parent, "vale")
    let_bob_build(@engine.world.areas["sanctum"])
    seen = ok(entity(area: "geography", kind: "zone", id: "vale"))
    refute_includes JSON.generate(seen), "hush", "not even its id"
    assert_includes JSON.generate(seen), "Notices"
    assert_equal 404, entity(area: "geography", kind: "note_board", id: "hush", where: "zone:vale")[0]

    assert_equal before, [JSON.generate(live.to_h), JSON.generate(geo.to_h)], "reading never changes the draft or the world"
  end

  # A draft that moves a zone Bob can't see above one he works in makes it
  # visible in the draft only: the live zone (its settings and records)
  # stays hidden, and a zone hidden on both sides is not even named.
  def test_each_side_of_a_zone_is_shown_only_where_this_role_may_see_it
    boot_studio
    live = @engine.world.geography
    live.create("vale", level: "region", name: "The Vale") unless live["vale"]
    live.create("secret", level: "continent", name: "Hidden Reach") unless live["secret"]
    live["secret"].description = "staff plans for the reach"
    zone_records(live["secret"], { "note_board" => { "plans" => { "name" => "Live plans" } } })
    @engine.world.areas["sanctum"].instance_variable_set(:@parent, "vale")
    let_bob_build(@engine.world.areas["sanctum"])
    @engine.workspace.start_geo(by: "owner")
    geo = @engine.workspace.geo_draft.geo
    geo.reparent(geo["vale"], "secret")
    geo["secret"].description = "now over the vale"
    zone_records(geo["secret"], { "note_board" => { "plans" => { "name" => "Draft plans" } } })
    geo.create("hush", level: "continent", name: "Hushed Isles")

    login("Bob")
    z = ok(entity(area: "geography", kind: "zone", id: "secret"))
    assert_nil z["live"], "the live zone stays hidden"
    assert_equal ["live"], z["hidden"]
    assert_equal "now over the vale", z["draft"]["description"]
    refute_includes JSON.generate(z), "staff plans", "nothing of the live side, settings or records"
    refute_includes JSON.generate(z), "Live plans"
    r = ok(entity(area: "geography", kind: "note_board", id: "plans", where: "zone:secret"))
    assert_nil r["live"]
    assert_equal "Draft plans", r["draft"]["name"]
    assert_equal ["live"], r["hidden"]
    assert_equal 404, entity(area: "geography", kind: "zone", id: "hush")[0], "hidden on both sides"

    lines = ok(http(:get, "/api/draft/diff?area=geography"))["lines"].join("\n")
    refute_includes lines, "hush", "a zone hidden on both sides isn't named in the diff"
    refute_includes lines, "Hushed Isles"
    assert_includes lines, "secret", "one visible in the draft is"
    preview = JSON.generate(ok(http(:get, "/api/draft/preview?area=geography"))["diff"])
    refute_includes preview, "hush"

    login("Owner")
    o = ok(entity(area: "geography", kind: "zone", id: "secret"))
    assert_equal "staff plans for the reach", o["live"]["description"], "staff see both sides"
    refute o.key?("hidden")
    assert_includes ok(http(:get, "/api/draft/diff?area=geography"))["lines"].join("\n"), "hush"
  end

  def test_geography_revision_diffs_hide_zones_too
    boot_studio
    live = @engine.world.geography
    login("Owner")
    ok(http(:post, "/api/draft/start", { "area" => "geography" }))
    @engine.workspace.geo_draft.geo.create("hush", level: "continent", name: "Hushed Isles")
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "isles" }))
    wait_for(10, -> { "published" }) { live["hush"] } if respond_to?(:wait_for)
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    first = revs.map { |r| r["n"] }.min
    assert_includes ok(http(:get, "/api/revision/diff?area=geography&a=#{first}"))["lines"].join("\n"), "hush"
    login("Bob")
    refute_includes ok(http(:get, "/api/revision/diff?area=geography&a=#{first}"))["lines"].join("\n"), "hush"
  end

  def test_area_settings_compare_side_by_side
    boot_studio
    login("Owner")
    ok(http(:post, "/api/draft/start", { "area" => "sanctum" }))
    @engine.workspace.draft("sanctum").area.name = "The Loud Sanctum"
    m = ok(entity(area: "sanctum", kind: "area", id: "sanctum"))
    assert_includes m["changed"], "name"
    assert_equal "The Loud Sanctum", m["draft"]["name"]
    refute m["live"].key?("rooms"), "settings only, not the rooms"
    refute m["draft"].key?("prototypes")
    login("Bob")
    assert_equal 403, entity(area: "sanctum", kind: "area", id: "sanctum")[0], "under the draft's own rule"
  end

  def test_the_review_compares_geography_and_settings_lines_in_the_front_end
    boot_studio
    live = @engine.world.geography
    live.create("vale", level: "region", name: "The Vale") unless live["vale"]
    @engine.workspace.start_geo(by: "owner")
    @engine.workspace.geo_draft.geo["vale"].name = "The Green Vale"
    @engine.workspace.geo_draft.geo.records["note_board"] = { "open" => { "name" => "Open" } }
    login("Owner")
    ok(http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Draft hall" }))
    @engine.workspace.draft("sanctum").area.name = "The Loud Sanctum"
    r = front([
                { "name" => "zone", "wait" => 600, "code" => "await entityDiff('geography', parseDiffLine('~ region vale: name'));" },
                { "name" => "global", "wait" => 600, "code" => "closeModal(); await entityDiff('geography', parseDiffLine('+ global note_board open'));" },
                { "name" => "settings", "wait" => 600, "code" => "closeModal(); await entityDiff('sanctum', parseDiffLine('~ area name'));" }
              ])
    assert_match(/Live.*The Vale.*Draft.*The Green Vale/m, step(r, "zone")["modal"])
    assert_match(/note_board open.*New in this draft/m, step(r, "global")["modal"])
    assert_match(/area sanctum settings.*name.*The Loud Sanctum/m, step(r, "settings")["modal"])
    asked = r["steps"].flat_map { |s| s["requests"].map { |q| q["path"] } }.grep(%r{/api/draft/entity})
    assert(asked.any? { |q| q.include?("kind=zone") && q.include?("id=vale") })
    assert(asked.any? { |q| q.include?("kind=note_board") && q.include?("where=global") })
    assert(asked.any? { |q| q.include?("kind=area") })
  end

  # -- 2. saving in order -----------------------------------------------------------------------------------

  RACE = <<~JS
    globalThis.sent = []; globalThis.gates = [];
    const save = (name, value) => { sent.push(value); return new Promise((res, rej) => gates.push({ res, rej })); };
    const tick = () => new Promise((r) => setTimeout(r, 5));
    globalThis.mk = () => { const x = UI.field({ name: 'name', kind: 'string', value: 'old' }, save); return { node: x.node, input: findNode(x.node, (n) => n.tagName === 'input') }; };
    globalThis.type = (f, v) => { f.input.value = v; f.input.dispatch('input'); };
    globalThis.state = (f) => ({ sent: sent.slice(), dirty: (f.node.attributes.class || '').split(' ').includes('dirty'), invalid: (f.node.attributes.class || '').split(' ').includes('invalid'), err: f.node.textContent });
    globalThis.tick = tick;
  JS

  def test_an_edit_made_while_saving_is_kept_and_sent_next
    boot_studio
    login("Owner")
    r = front([
                { "name" => "ok", "wait" => 50, "code" => RACE + <<~JS, "result" => "JSON.stringify(out)" },
                  const f = mk(); globalThis.out = {};
                  type(f, 'one'); const p1 = f.node.commit();
                  type(f, 'two'); f.node.commit();                      // while 'one' is on its way
                  out.during = state(f);
                  gates[0].res(); await tick();
                  out.afterFirst = state(f);                            // 'one' saved; 'two' still unsaved and sent
                  gates[1].res(); await tick(); await tick();
                  out.end = state(f);
                  await p1;
                JS
                { "name" => "fail", "wait" => 50, "code" => <<~JS, "result" => "JSON.stringify(out)" }
                  sent.length = 0; gates.length = 0;
                  const f = mk(); globalThis.out = {};
                  type(f, 'bad'); f.node.commit();
                  type(f, 'good'); f.node.commit();
                  gates[0].rej(new Error('the server said no')); await tick();
                  out.afterFail = state(f);                             // the fix goes next
                  gates[1].res(); await tick(); await tick();
                  out.end = state(f);
                  sent.length = 0; gates.length = 0;
                  const g = mk();
                  type(g, 'nope'); g.node.commit(); g.node.commit();
                  gates[0].rej(new Error('rejected')); await tick(); await tick();
                  out.alone = state(g);                                 // nothing newer: not resent, still unsaved
                JS
              ])
    a = JSON.parse(step(r, "ok")["result"])
    assert_equal %w[one], a["during"]["sent"], "one save at a time"
    assert a["during"]["dirty"]
    assert_equal %w[one two], a["afterFirst"]["sent"], "the later edit is sent after the first"
    assert a["afterFirst"]["dirty"], "and is not marked saved before it is"
    refute a["end"]["dirty"]
    b = JSON.parse(step(r, "fail")["result"])
    assert_equal %w[bad good], b["afterFail"]["sent"]
    refute b["end"]["dirty"]
    refute b["end"]["invalid"], "the fix clears the message"
    assert_equal %w[nope], b["alone"]["sent"]
    assert b["alone"]["dirty"]
    assert b["alone"]["invalid"]
    assert_match(/rejected/, b["alone"]["err"])
  end

  def test_quick_edits_against_the_server_end_with_the_last_value
    boot_studio
    login("Owner")
    r = front([{ "name" => "quick", "wait" => 1200, "code" => <<~JS, "result" => "JSON.stringify({ dirty: UI.dirty.size, cls: fld.node.attributes.class })" }])
      S.area = 'sanctum';
      const f = (await get('/api/room', { id: 'sanctum:hall' })).fields.find((x) => x.name === 'name');
      globalThis.fld = UI.field(f, (name, value) => api('/api/room/set', { id: 'sanctum:hall', field: name, value }));
      const input = findNode(fld.node, (x) => x.tagName === 'input');
      for (const v of ['First', 'Second', 'Third']) { input.value = v; input.dispatch('input'); fld.node.commit(); }
      while (fld.node.pending()) await fld.node.pending();
    JS
    res = JSON.parse(step(r, "quick")["result"])
    assert_equal 0, res["dirty"]
    assert_equal "Third", @engine.workspace.draft("sanctum").area.rooms["sanctum:hall"].name
    assert_equal "Third", ok(http(:get, "/api/room?id=sanctum:hall"))["fields"].find { |f| f["name"] == "name" }["value"]
  end

  # -- 3. structured values round-trip -----------------------------------------------------------------------

  EFFECTS = [{ "type" => "damage", "amount" => 5, "tags" => %w[fire area] },
             { "type" => "status", "when" => { "all" => [{ "stat" => "str", "min" => 3 }, { "not" => { "flag" => "warded" } }] },
               "modifiers" => [{ "stat" => "armor", "add" => -2.5 }], "note" => nil }].freeze
  REQUIRES = [{ "skill" => "magic", "min" => 2 }, [1, 2], "level 5"].freeze

  def seed_records
    ok(http(:post, "/api/record/create", { "type" => "combat_action", "where" => "sanctum", "id" => "blast",
                                           "data" => { "name" => "Blast", "effects" => EFFECTS, "requires" => REQUIRES } }))
    ok(http(:post, "/api/record/create", { "type" => "quest", "where" => "sanctum", "id" => "chores",
                                           "data" => { "name" => "Chores", "steps" => ["Kill 5 rats", "Fetch water, then rest"] } }))
  end

  def rec(type, id) = ok(http(:get, "/api/record?type=#{type}&where=sanctum&id=#{id}"))

  def test_nested_values_reach_the_editor_as_json
    boot_studio
    login("Owner")
    seed_records
    fx = rec("combat_action", "blast")["fields"]
    eff = field(fx, "effects")
    assert_equal "json", eff["kind"]
    assert_equal EFFECTS, eff["json"], "the value itself, nested lists and nulls included"
    assert_equal EFFECTS, JSON.parse(eff["value"]), "and the text form is JSON too, not Ruby's"
    assert_equal REQUIRES, field(fx, "requires")["json"]
    steps = field(rec("quest", "chores")["fields"], "steps")
    assert_equal ["Kill 5 rats", "Fetch water, then rest"], steps["json"], "phrases stay whole"
    assert_equal "Kill 5 rats Fetch water, then rest", steps["value"], "the old text value, unchanged for older clients"
    assert_equal "Chores", field(rec("quest", "chores")["fields"], "name")["value"]
    refute field(rec("quest", "chores")["fields"], "name").key?("json"), "plain fields as before"
  end

  def test_structured_editors_save_valid_json_and_round_trip
    boot_studio
    login("Owner")
    seed_records
    save = "(name, value) => api('/api/record/set', { type: T, where: 'sanctum', id: I, field: name, value })"
    r = front([
                { "name" => "untouched", "wait" => 900, "code" => <<~JS, "result" => "JSON.stringify(out)" },
                  globalThis.out = {}; globalThis.T = 'combat_action'; globalThis.I = 'blast';
                  const f = (await get('/api/record', { type: T, where: 'sanctum', id: I })).fields.find((x) => x.name === 'effects');
                  globalThis.fx = UI.field(f, #{save});
                  out.dirty = UI.dirty.size;
                  await fx.node.commit();                                  // nothing changed: nothing sent
                  out.raw = !!findNode(fx.node, (n) => n.tagName === 'textarea' && (n.attributes['aria-label'] || '') === 'JSON');
                JS
                { "name" => "nested", "wait" => 900, "code" => <<~JS, "result" => "JSON.stringify(out)" },
                  globalThis.out = {};
                  // the damage amount, deep in the first effect
                  const n = findNode(fx.node, (x) => x.tagName === 'input' && x.attributes.type === 'number' && x.value === '5');
                  n.value = '7'; n.dispatch('input');
                  out.dirty = UI.dirty.size;
                  await fx.node.commit();
                  out.after = UI.dirty.size;
                JS
                { "name" => "badraw", "wait" => 900, "code" => <<~JS, "result" => "JSON.stringify(out)" },
                  globalThis.out = {};
                  findNode(fx.node, (x) => x.tagName === 'button' && x.textContent === 'Raw JSON').click();
                  const ta = findNode(fx.node, (x) => x.tagName === 'textarea' && (x.attributes['aria-label'] || '').endsWith('as JSON'));
                  out.parses = (() => { try { JSON.parse(ta.value); return true; } catch (e) { return false; } })();
                  ta.value = '[{"type":"damage","amount":9}]'; ta.dispatch('input');   // a valid edit first,
                  ta.value = '[{"type": "damage", "amount": '; ta.dispatch('input');  // then text that isn't JSON
                  await fx.node.commit();
                  out.cls = fx.node.attributes.class; out.text = fx.node.textContent;
                  ta.value = '[{"type":"heal","amount":3,"extra":{"list":[1,{"deep":null}]}}]'; ta.dispatch('input');
                  await fx.node.commit();
                  out.cls2 = fx.node.attributes.class; out.dirty = UI.dirty.size;
                JS
                { "name" => "phrases", "wait" => 900, "code" => <<~JS, "result" => "JSON.stringify(out)" }
                  globalThis.out = {}; T = 'quest'; I = 'chores';
                  const f = (await get('/api/record', { type: T, where: 'sanctum', id: I })).fields.find((x) => x.name === 'steps');
                  const q = UI.field(f, #{save});
                  const ta = findNode(q.node, (x) => x.tagName === 'textarea');
                  out.shown = ta.value;
                  ta.value = ta.value + '\\nReport back, with care'; ta.dispatch('input');
                  await q.node.commit();
                  out.dirty = UI.dirty.size;
                JS
              ])
    u = JSON.parse(step(r, "untouched")["result"])
    assert_equal 0, u["dirty"]
    refute u["raw"], "a structured editor, not the raw fallback"
    assert_empty step(r, "untouched")["requests"].grep(%r{/api/record/set}), "an untouched editor saves nothing"
    n = JSON.parse(step(r, "nested")["result"])
    assert_equal 1, n["dirty"]
    assert_equal 0, n["after"]
    want = JSON.parse(JSON.generate(EFFECTS))
    want[0]["amount"] = 7
    sent = step(r, "nested")["requests"].select { |q| q["path"].include?("/api/record/set") }
    assert_equal 1, sent.size
    assert_equal want, JSON.parse(sent[0]["body"]["value"]), "one number changed; conditions, modifiers, fractions and nulls exactly as they were"
    assert_equal({ "type" => "status", "when" => want[1]["when"], "modifiers" => want[1]["modifiers"], "note" => nil },
                 JSON.parse(sent[0]["body"]["value"])[1].slice("type", "when", "modifiers", "note"))
    assert_equal REQUIRES, rec("combat_action", "blast")["data"]["requires"], "other fields untouched"
    @engine.workspace.draft("sanctum").area.records["combat_action"]["blast"].then { |x| refute_nil x }

    b = JSON.parse(step(r, "badraw")["result"])
    assert b["parses"], "raw mode shows valid JSON"
    assert_includes b["cls"], "invalid"
    assert_match(/highlighted|JSON/, b["text"])
    sets = step(r, "badraw")["requests"].select { |q| q["path"].include?("/api/record/set") }
    assert_equal 1, sets.size, "invalid JSON is never sent (nor the last valid text behind it); the fixed text is, once"
    refute_includes sets[0]["body"]["value"], "\"amount\":9"
    assert_kind_of String, sets[0]["body"]["value"]
    JSON.parse(sets[0]["body"]["value"]) # (valid JSON on the wire)
    refute_includes b["cls2"], "invalid"
    assert_equal 0, b["dirty"]
    assert_equal [{ "type" => "heal", "amount" => 3, "extra" => { "list" => [1, { "deep" => nil }] } }], rec("combat_action", "blast")["data"]["effects"]

    pz = JSON.parse(step(r, "phrases")["result"])
    assert_equal "Kill 5 rats\nFetch water, then rest", pz["shown"], "one phrase per line"
    assert_equal 0, pz["dirty"]
    assert_equal ["Kill 5 rats", "Fetch water, then rest", "Report back, with care"], rec("quest", "chores")["data"]["steps"]
  end

  def test_value_editors_keep_types
    boot_studio
    login("Owner")
    r = front([{ "name" => "types", "wait" => 50, "code" => <<~JS, "result" => "JSON.stringify(out)" }])
      globalThis.out = {};
      let last;
      const ed = UI.valueEditor({ a: null, n: 1.5, words: ['two words', 'two words'], nums: [1, 2] }, (v) => { last = v; });
      const nul = findNode(ed, (x) => x.tagName === 'input' && x.attributes.placeholder === '(none)');
      nul.value = 'set'; nul.dispatch('input'); out.set = last.a;
      nul.value = ''; nul.dispatch('input'); out.cleared = last.a;
      const num = findNode(ed, (x) => x.tagName === 'input' && x.attributes.type === 'number' && x.value === '1.5');
      num.value = '1e'; num.dispatch('input'); out.nan = last.n;
      const add = findNode(ed, (x) => x.tagName === 'input' && x.attributes['aria-label'] === 'add an entry');
      add.value = 'three more words'; for (const l of add.listeners.keydown) l({ key: 'Enter', preventDefault() {} });
      out.words = last.words; out.nums = last.nums;
      const chips = []; const walk = (x) => { if ((x.attributes && x.attributes.class) === 'chip') chips.push(x); for (const c of x.children || []) walk(c); }; walk(ed);
      out.chips = chips.length;
    JS
    t = JSON.parse(step(r, "types")["result"])
    assert_equal "set", t["set"]
    assert_nil t["cleared"], "null stays null, not an empty string"
    assert_equal 1.5, t["nan"], "an unfinished number is not sent as null"
    assert_equal ["two words", "two words", "three more words"], t["words"], "phrases and repeats kept, a new phrase whole"
    assert_equal [1, 2], t["nums"], "numbers stay numbers"
    assert_equal 5, t["chips"]
  end
end
