# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# The modernized Studio (1.0.0), end to end: the server's additions (editor
# hints on fields, map overlays, one draft entity beside its live version,
# preview colour depth) over real HTTP, and the real front end
# (public/studio/studio-ui.js and studio.js under Node, against the real
# server): navigation, the context inspector, structured fields with the
# server's own validation, the map, drafts, publishing, undo and redo,
# permissions and errors. A real browser checks the layout at four screen
# sizes when Chrome and Playwright are installed.
class TestStudioWorkspace < Minitest::Test
  include IntegrationHelpers

  include StudioFrontHelpers

  # -- the server's additions ------------------------------------------------------------------------------

  def test_fields_carry_editor_hints_from_the_engine_schemas
    boot_studio
    login("Owner")
    room = ok(http(:get, "/api/room?id=sanctum:hall"))
    f = room["fields"]
    assert_equal "string", field(f, "name")["kind"]
    assert_equal "Basics", field(f, "name")["group"]
    assert_equal "text", field(f, "description")["kind"]
    assert_equal "coords", field(f, "coords")["kind"]
    assert_equal "Placement", field(f, "coords")["group"]
    assert_equal "flags", field(f, "flags")["kind"]
    assert_includes field(f, "flags")["options"], "dark", "the known room flags, from the validator"
    assert_equal "id", field(f, "terrain")["kind"]
    assert_includes field(f, "terrain")["options"], "default"
    assert_equal "int", field(f, "lighting")["kind"]
    assert_equal [0, 100], field(f, "lighting")["range"], "Attributes::SCHEMA's range"
    assert_equal "bool", field(f, "indoors")["kind"]
    assert_equal "Environment", field(f, "indoors")["group"]
    assert_equal "hash", field(f, "props")["kind"]
    ex = room["exits"].first["fields"]
    assert_equal "ref", field(ex, "to")["kind"]
    assert_equal YamiMUD::Exit::FLAGS, field(ex, "flags")["options"]
    shop = ok(http(:get, "/api/records?type=shop")).then { |l| l["items"].first }
    if shop
      rec = ok(http(:get, "/api/record?type=shop&id=#{shop['id']}&where=#{shop['where']}"))
      assert_equal "num", field(rec["fields"], "markup")["kind"], "record fields: their declared type"
      assert_equal "bool", field(rec["fields"], "unlimited")["kind"]
      assert_equal "refs", field(rec["fields"], "sells")["kind"]
    end
    # the values are still the plain text the editors always sent: unchanged
    assert_kind_of String, field(f, "flags")["value"]
    code, body = http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "lighting", "value" => "500" })
    assert_equal 422, code, "the server still validates every value"
    assert_match(/lighting/, body["error"])
  end

  def test_map_overlays_show_what_holds_each_room_only_when_asked
    boot_studio
    login("Owner")
    plain = ok(http(:get, "/api/map?area=marches"))
    refute(plain["rooms"].any? { |r| r.key?("overlay") }, "no overlays unless asked: map windows stay small")
    m = ok(http(:get, "/api/map?area=marches&overlays=1"))
    gate = m["rooms"].find { |r| r["id"] == "marches:gate" }
    assert_equal %w[the_marches highwater], gate["overlay"]["territory"].map { |t| t["id"] }, "outermost first"
    e = ok(http(:get, "/api/map?area=estates&overlays=1"))
    cottage = e["rooms"].find { |r| r["id"] == "estates:cottage" }
    assert_equal "rose_cottage", cottage["overlay"]["property"]["id"]
    assert cottage["overlay"]["property"]["entrance"]
    w = ok(http(:get, "/api/map?area=wilds&overlays=1"))
    assert(w["rooms"].any? { |r| r.dig("overlay", "deposits").to_i.positive? })
    login("Bob")
    assert_equal 403, http(:get, "/api/map?area=estates&overlays=1")[0], "the same rule as the map itself"
  end

  def test_a_draft_entity_beside_its_live_version
    boot_studio
    login("Owner")
    ok(http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "The Great Hall" }))
    d = ok(http(:get, "/api/draft/entity?area=sanctum&kind=room&id=sanctum:hall"))
    assert_equal ["name"], d["changed"]
    assert_equal "The Great Hall", d["draft"]["name"]
    refute_equal "The Great Hall", d["live"]["name"]
    ok(http(:post, "/api/room/create", { "area" => "sanctum", "name" => "A new nook", "x" => 9, "y" => 9, "z" => 0 })).then do |r|
      n = ok(http(:get, "/api/draft/entity?area=sanctum&kind=room&id=#{r['id']}"))
      assert_nil n["live"], "new in the draft"
      assert_equal "A new nook", n["draft"]["name"]
    end
    assert_equal 404, http(:get, "/api/draft/entity?area=sanctum&kind=room&id=sanctum:nowhere")[0]
    assert_equal 404, http(:get, "/api/draft/entity?area=wilds&kind=room&id=wilds:depot")[0], "no draft of that area"
    login("Bob")
    assert_equal 403, http(:get, "/api/draft/entity?area=sanctum&kind=room&id=sanctum:hall")[0], "only who may see the draft"
  end

  def test_preview_colour_depths
    boot_studio
    login("Owner")
    base = { "kind" => "text", "text" => "{#ff8000}orange{x} {bold}bold{x}", "theme" => "default", "width" => 60 }
    css = ->(c) { ok(http(:post, "/api/presentation/preview", base.merge(c ? { "color" => c } : {})))["segments"].map(&:last).compact.join(";") }
    assert_includes css.(nil), "color:#ff8000", "true colour by default"
    refute_includes css.("16"), "#ff8000", "16 colours: the nearest of them"
    assert_match(/color:/, css.("16"))
    assert_match(/color:/, css.("256"))
    refute_match(/color:/, css.("none"), "no colour")
    assert_includes css.("none"), "font-weight:bold", "bold still shows"
  end

  def test_static_files_keep_the_studio_safe
    boot_studio
    code, js = http(:get, "/studio-ui.js")
    assert_equal 200, code
    assert_includes @last["content-security-policy"], "style-src 'self'"
    page = http(:get, "/")[1]
    refute_match(/<script>|<style|style="/, page, "no inline scripts or styles: the CSP would refuse them")
    [js, http(:get, "/studio.js")[1]].each do |src|
      refute_match(/\.innerHTML\s*=|insertAdjacentHTML|outerHTML\s*=/, src, "nodes and text only, never HTML")
      refute_match(/setAttribute\("style"/, src, "styles through the CSSOM, not inline attributes")
    end
    # the logo's colours and the client's letters, served from here
    assert_match(/theme: "yamimud"/, js)
    assert_match(/<symbol id="mark"/, page)
    code, font = http(:get, "/fonts/JetBrainsMono-Regular.woff")
    assert_equal [200, "wOFF", "font/woff"], [code, font.byteslice(0, 4), @last["content-type"]]
    assert_match(/max-age=\d+/, @last["cache-control"])
    assert_equal 404, http(:get, "/fonts/../studio.js")[0]
    css = http(:get, "/studio.css")[1]
    assert_includes css, %([data-theme="yamimud"])
    assert_includes css, "prefers-reduced-motion"
    assert_includes css, ":focus-visible"
    %w[light contrast].each { |t| assert_includes css, %([data-theme="#{t}"]) }
    %w[1280px 1100px 760px].each { |w| assert_includes css, "max-width: #{w}", "secondary panels give way below #{w}" }
  end

  # -- the real front end ------------------------------------------------------------------------------

  def test_navigation_groups_every_system_with_search_favourites_and_recents
    boot_studio
    login("Owner")
    r = front([
                { "name" => "start", "wait" => 1200, "code" => "await start(await api('/api/session'));",
                  "result" => "JSON.stringify({ cats: NAV.map(([c]) => c), ids: NAV.flatMap(([, i]) => i.map(([id]) => id)) })" },
                { "name" => "filter", "wait" => 300, "code" => "S.navQ = 'territ'; renderNav();", "result" => "JSON.stringify(navMatches())" },
                { "name" => "filter2", "wait" => 300, "code" => "S.navQ = 'warfare'; renderNav();", "result" => "JSON.stringify(navMatches())" },
                { "name" => "fav", "wait" => 300, "code" => "S.navQ = ''; toggleFavorite('territory'); showTab('property');",
                  "result" => "JSON.stringify({ fav: UI.prefs.get('favorites'), recent: UI.prefs.get('recent').slice(0, 2), title: $('work-title').textContent })" }
              ])
    nav = JSON.parse(step(r, "start")["result"])
    assert_equal ["World building", "Content creation", "Character systems", "Combat and gameplay", "Economy and resources",
                  "Organizations and warfare", "Presentation", "Administration"], nav["cats"]
    tabs = JSON.parse(r["tabs"]).map(&:first)
    assert_equal tabs.sort, nav["ids"].sort, "every system in exactly one group"
    assert_equal nav["ids"].uniq, nav["ids"]
    assert_includes step(r, "start")["nav"], "Organizations and warfare"
    assert_equal ["territory"], JSON.parse(step(r, "filter")["result"])
    assert_equal %w[territory property warfare construction], JSON.parse(step(r, "filter2")["result"]), "by group too"
    f = JSON.parse(step(r, "fav")["result"])
    assert_equal ["territory"], f["fav"]
    assert_equal %w[property map], f["recent"]
    assert_equal "Property", f["title"]
    assert_includes step(r, "fav")["nav"], "Favourites"
    assert_includes step(r, "fav")["crumbs"], "Organizations and warfare"
  end

  def test_the_inspector_shows_what_is_selected_in_sections
    boot_studio
    login("Owner")
    r = front([
                { "name" => "room", "wait" => 1500, "code" => "S.area = 'marches'; await selectRoom('marches:gate');" },
                { "name" => "area", "wait" => 900, "code" => "S.tab = 'map'; await openArea('estates');" },
                { "name" => "record", "wait" => 900, "code" => "const l = await get('/api/records', { type: 'shop' }); const s = l.items[0]; if (s) await editRecord('shop', s.id, s.where);" }
              ])
    room = step(r, "room")["inspector"]
    %w[Room Basics Exits Territories].each { |t| assert_includes room, t }
    assert_includes room, "NPCs and objects placed here"
    assert_includes room, "Highwater", "the territory's own panel, as a section"
    assert_includes room, "Live", "live or draft, in the header"
    area = step(r, "area")["inspector"]
    assert_includes area, "Area"
    assert_includes area, "rooms"
    rec = step(r, "record")["inspector"]
    assert_includes rec, "Shop" if rec.include?("shop")
    assert_includes rec, "Duplicate"
  end

  def test_structured_fields_save_through_the_server_and_show_its_messages
    boot_studio
    login("Owner")
    r = front([
                { "name" => "kinds", "wait" => 300, "code" => <<~JS,
                  globalThis.out = {};
                  const save = async () => true;
                  for (const f of [{ name: 'flags', kind: 'flags', value: 'dark', options: ['dark', 'safe', 'no_map'] }, { name: 'indoors', kind: 'bool', value: 'yes' },
                                   { name: 'coords', kind: 'coords', value: '1 2 0' }, { name: 'props', kind: 'hash', value: '{"a":1,"b":[1,2]}' },
                                   { name: 'keywords', kind: 'list', value: 'hall stone' }, { name: 'lighting', kind: 'int', value: '40', range: [0, 100] },
                                   { name: 'size', kind: 'enum', value: 'small', options: ['tiny', 'small', 'large'] }]) {
                    const n = UI.field(f, save).node;
                    const count = (pred) => { let c = 0; const walk = (x) => { if (pred(x)) c++; for (const k of x.children || []) walk(k); }; walk(n); return c; };
                    out[f.name] = { checkboxes: count((x) => x.tagName === 'input' && x.attributes.type === 'checkbox'), numbers: count((x) => x.attributes && x.attributes.type === 'number'),
                                    selects: count((x) => x.tagName === 'select'), chips: count((x) => (x.attributes.class || '').split(' ').includes('chip')), text: n.textContent };
                  }
                JS
                  "result" => "JSON.stringify(out)" },
                { "name" => "invalid", "wait" => 800, "code" => <<~JS,
                  S.area = 'sanctum';
                  const f = (await get('/api/room', { id: 'sanctum:hall' })).fields.find((x) => x.name === 'lighting');
                  globalThis.fld = UI.field(f, (name, value) => api('/api/room/set', { id: 'sanctum:hall', field: name, value }));
                  const input = findNode(fld.node, (x) => x.tagName === 'input');
                  input.value = '500'; input.dispatch('input'); await fld.node.commit();
                JS
                  "result" => "JSON.stringify({ cls: fld.node.attributes.class, text: fld.node.textContent, dirty: UI.dirty.size })" },
                { "name" => "valid", "wait" => 800, "code" => "const input = findNode(fld.node, (x) => x.tagName === 'input'); input.value = '60'; input.dispatch('input'); await fld.node.commit();",
                  "result" => "JSON.stringify({ cls: fld.node.attributes.class, dirty: UI.dirty.size })" }
              ])
    k = JSON.parse(step(r, "kinds")["result"])
    assert_equal 3, k["flags"]["checkboxes"], "one toggle per known flag"
    assert_equal 1, k["indoors"]["checkboxes"]
    assert_equal 3, k["coords"]["numbers"], "x, y and z"
    assert_includes k["props"]["text"], "Raw JSON", "structured, with the raw form a click away"
    assert_equal 2, k["keywords"]["chips"]
    assert_equal 1, k["lighting"]["numbers"]
    assert_equal 1, k["size"]["selects"]
    bad = JSON.parse(step(r, "invalid")["result"])
    assert_includes bad["cls"], "invalid"
    assert_match(/lighting/, bad["text"], "the server's own message, under the field")
    assert_equal 1, bad["dirty"], "still unsaved"
    good = JSON.parse(step(r, "valid")["result"])
    refute_includes good["cls"], "invalid"
    assert_equal 0, good["dirty"]
    assert_equal "60", ok(http(:get, "/api/room?id=sanctum:hall"))["fields"].find { |f| f["name"] == "lighting" }["value"]
  end

  def test_the_map_fits_finds_overlays_and_one_way_exits
    boot_studio
    login("Owner")
    ok(http(:post, "/api/exit/create", { "room" => "marches:gate", "dir" => "up", "to" => "marches:crossroads", "back" => false }))
    r = front([
                { "name" => "map", "wait" => 1500, "code" => "UI.prefs.set('map', { labels: true, overlays: true, legend: true, grid: true }); S.area = 'marches'; S.tab = 'map'; S.fitted = false; await viewMap();",
                  "result" => "JSON.stringify({ rooms: S.mapData.rooms.length, overlays: S.mapData.rooms.filter((r) => r.overlay).length, scale: S.view.scale })" },
                { "name" => "search", "wait" => 300, "code" => "S.mapSearch = 'gate'; renderMap();", "result" => "JSON.stringify(mapHits().map((r) => r.id))" },
                { "name" => "zoom", "wait" => 300, "code" => "S.mapSearch = ''; zoomTo(['marches:gate']);",
                  "result" => "JSON.stringify({ x: S.view.x, y: S.view.y, gate: S.mapData.rooms.find((r) => r.id === 'marches:gate') })" },
                { "name" => "select", "wait" => 300, "code" => "S.mapData.rooms.forEach((r) => S.sel.add(r.id)); renderMap();" }
              ])
    m = step(r, "map")
    assert(m["requests"].any? { |q| q["path"].start_with?("/api/map?") && q["path"].include?("overlays=1") })
    data = JSON.parse(m["result"])
    assert_operator data["overlays"], :>, 0
    assert_includes m["view"], "Overlays"
    assert_includes m["view"], "one way (arrow)", "the legend"
    assert_includes m["view"], "editing the draft"
    assert_equal ["marches:gate"], JSON.parse(step(r, "search")["result"])
    assert_includes step(r, "search")["view"], "1 found"
    z = JSON.parse(step(r, "zoom")["result"])
    assert_equal [z["gate"]["x"], z["gate"]["y"]], [z["x"], z["y"]], "zoom to selection centres on it"
    assert_includes step(r, "select")["view"], "selected"
    assert_includes step(r, "select")["view"], "Bulk edit"
  end

  def test_drafts_review_compare_publish_undo_and_redo
    boot_studio
    login("Owner")
    ok(http(:post, "/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "The Great Hall" }))
    r = front([
                { "name" => "review", "wait" => 1500, "code" => "S.area = 'sanctum'; S.tab = 'drafts'; S.review = 'changes'; await viewDrafts(); await reviewDraft('sanctum');" },
                { "name" => "compare", "wait" => 900, "code" => "await entityDiff('sanctum', parseDiffLine('~ room sanctum:hall: name'));" },
                { "name" => "undo", "wait" => 900, "code" => "closeModal(); await history('undo');" },
                { "name" => "redo", "wait" => 900, "code" => "await history('redo');" },
                { "name" => "ask", "wait" => 400, "code" => "S.tab = 'drafts'; publishDraft('sanctum', 'renamed the hall', false, { added: 0, changed: 1, removed: 0, errs: [], warns: [], stale: false });" },
                { "name" => "confirm", "wait" => 1500, "code" => "findNode($('modal-body'), (x) => x.attributes && x.attributes['data-role'] === 'confirm').click();" }
              ])
    rv = step(r, "review")["view"]
    assert_includes rv, "Review sanctum"
    assert_includes rv, "changed"
    assert_includes rv, "sanctum:hall"
    assert_includes rv, "Validation"
    assert_includes rv, "Publish"
    cmp = step(r, "compare")["modal"]
    assert_includes cmp, "Live"
    assert_includes cmp, "Draft"
    assert_includes cmp, "The Great Hall"
    assert(step(r, "undo")["requests"].any? { |q| q["path"] == "/api/draft/undo" })
    assert(step(r, "redo")["requests"].any? { |q| q["path"] == "/api/draft/redo" })
    ask = step(r, "ask")
    assert_includes ask["modal"], "Publish sanctum?", "never published without asking"
    assert_includes ask["modal"], "renamed the hall"
    refute(ask["requests"].any? { |q| q["path"] == "/api/draft/publish" }, "nothing published by asking")
    assert(step(r, "confirm")["requests"].any? { |q| q["path"] == "/api/draft/publish" && q["body"]["message"] == "renamed the hall" })
    revs = ok(http(:get, "/api/revisions?area=sanctum"))["revisions"]
    assert(revs.any? { |x| x["message"] == "renamed the hall" })
    assert_equal "The Great Hall", ok(http(:get, "/api/room?id=sanctum:hall"))["fields"].find { |f| f["name"] == "name" }["value"]
  end

  def test_editing_a_field_never_publishes
    boot_studio
    login("Owner")
    front([{ "name" => "edit", "wait" => 900, "code" => <<~JS }])
      const f = (await get('/api/room', { id: 'sanctum:hall' })).fields.find((x) => x.name === 'name');
      const fld = UI.field(f, (name, value) => api('/api/room/set', { id: 'sanctum:hall', field: name, value }));
      const input = findNode(fld.node, (x) => x.tagName === 'input'); input.value = 'Draft only'; input.dispatch('input'); await fld.node.commit();
    JS
    assert_equal "Draft only", ok(http(:get, "/api/room?id=sanctum:hall"))["fields"].find { |f| f["name"] == "name" }["value"], "in the draft"
    refute_equal "Draft only", @engine.world.room("sanctum:hall").name, "live is unchanged until published"
  end

  def test_permissions_and_errors_reach_the_builder
    boot_studio
    login("Bob")
    r = front([
                { "name" => "start", "wait" => 1200, "code" => "await start(await api('/api/session'));" },
                { "name" => "denied", "wait" => 700, "code" => "try { await openArea('estates'); } catch (e) {}" },
                { "name" => "drafts", "wait" => 900, "code" => "showTab('drafts');" }
              ], errors_ok: true)
    assert_includes step(r, "start")["nav"], "Map", "the systems are listed; the server decides what may be done"
    assert_match(/area|permission|denied/i, step(r, "denied")["toast"], "the server's refusal, shown")
    assert_includes step(r, "drafts")["view"], "No drafts"
    assert_includes step(r, "denied")["activity"], "Activity"
  end

  # The layout in a real browser, at four screen sizes: nothing overflows
  # the top bar, the panels give way, and no script error or CSP violation.
  def test_layouts_at_four_screen_sizes
    py = %w[python3].find { |n| system("command -v #{n} > /dev/null 2>&1") }
    chrome = %w[/usr/bin/google-chrome /usr/bin/chromium /usr/bin/chromium-browser].find { |c| File.executable?(c) }
    skip "Chrome and Playwright are needed" unless py && chrome && system(py, "-c", "import playwright", err: File::NULL)
    boot_studio
    script = File.join(@root, "layout.py")
    File.write(script, <<~PY)
      import asyncio, json, sys
      from playwright.async_api import async_playwright
      URL = "http://127.0.0.1:#{@engine.studio.port}/"
      async def run():
          out = {}
          async with async_playwright() as p:
              b = await p.chromium.launch(executable_path="#{chrome}", args=["--no-sandbox"])
              for w, h in [(1440, 900), (1024, 768), (768, 1024), (390, 844)]:
                  ctx = await b.new_context(viewport={"width": w, "height": h})
                  page = await ctx.new_page()
                  errs = []
                  page.on("console", lambda m: errs.append(m.text) if m.type == "error" and "401" not in m.text else None)
                  page.on("pageerror", lambda e: errs.append(str(e)))
                  await page.goto(URL)
                  await page.fill("#login-account", "Owner"); await page.fill("#login-password", "secret123")
                  await page.click("#login-form button[type=submit]")
                  await page.wait_for_selector("#app:not(.hidden)")
                  await page.evaluate("openArea('sanctum').then(() => showTab('map'))")
                  await page.wait_for_timeout(1200)
                  await page.evaluate("selectRoom('sanctum:hall')")
                  await page.wait_for_timeout(800)
                  out[w] = await page.evaluate("""() => {
                    const vis = (id) => { const n = document.getElementById(id); if (!n) return false; const s = getComputedStyle(n); return s.display !== 'none' && n.getBoundingClientRect().width > 0; };
                    const top = document.querySelector('.top');
                    return { topOverflow: top.scrollWidth - top.clientWidth, pageOverflow: document.documentElement.scrollWidth - innerWidth,
                             nav: vis('nav'), explorer: vis('explorer'), inspector: vis('inspector'), map: vis('mapsvg'),
                             inspectorText: document.getElementById('inspector').textContent.includes('Basics') };
                  }""")
                  out[w]["errors"] = errs
                  await ctx.close()
              await b.close()
          print(json.dumps(out))
      asyncio.run(run())
    PY
    stdout, stderr, st = Open3.capture3({ "NO_PROXY" => "127.0.0.1,localhost", "no_proxy" => "127.0.0.1,localhost" }, py, script)
    skip "the browser could not start here: #{stderr.lines.last}" unless st.success?
    res = JSON.parse(stdout.lines.last)
    res.each do |w, x|
      assert_operator x["topOverflow"], :<=, 1, "#{w}px: the top bar fits"
      assert_operator x["pageOverflow"], :<=, 1, "#{w}px: no sideways scrolling"
      assert x["map"], "#{w}px: the map shows"
      assert x["inspectorText"], "#{w}px: the inspector has the room"
      assert_empty x["errors"], "#{w}px: no script errors or CSP violations"
    end
    assert res["1440"]["explorer"] && res["1440"]["inspector"] && res["1440"]["nav"], "desktop: every panel"
    refute res["1024"]["explorer"], "tablet: the explorer is a drawer, closed"
    assert res["1024"]["inspector"], "tablet: the inspector opens as a drawer for a selection"
    refute res["390"]["nav"], "phone: the navigation is a drawer"
  end
end
