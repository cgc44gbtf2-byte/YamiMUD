// The Studio's map in a real browser (Playwright, if it is installed),
// against a running Studio: every tool, with the mouse. Prints what came of
// it as JSON for test/integration/test_mapping_studio_browser.rb.
"use strict";
const path = require("path");
let pw = null;
for (const p of [process.env.YAMIMUD_PLAYWRIGHT, "playwright", "playwright-core", ...(process.env.NODE_PATH || "").split(path.delimiter).filter(Boolean).map((d) => path.join(d, "playwright")), "/usr/lib/node_modules/playwright", "/usr/local/lib/node_modules/playwright"].filter(Boolean)) { try { pw = require(p); break; } catch (e) { /* the next one */ } }
if (process.argv[2] === "available") { process.stdout.write(pw ? "yes" : "no"); process.exit(0); }

const out = { errors: [] };
(async () => {
  const { launch, context } = require("./browsers.js"); const b = await launch(pw);
  const p = await (await context(b, { viewport: { width: 1440, height: 900 } })).newPage();
  p.on("pageerror", (e) => out.errors.push(String(e.stack)));
  p.on("response", (r) => { if (r.status() >= 400 && r.status() !== 401 && !/\/(extraction|territory|property)\/room/.test(r.url())) out.errors.push(`${r.status()} ${r.url()}`); });
  const wait = (n) => p.waitForTimeout(n);
  await p.goto(process.argv[3]); await p.fill("#login-account", "Owner"); await p.fill("#login-password", "secret123"); await p.click("#login-submit");
  await p.waitForSelector("#tree .area, #tree li"); await p.evaluate(() => openArea("vale")); await p.waitForSelector("g.room");
  const settle = async () => { await p.waitForLoadState("networkidle"); await wait(250); };
  const at = (id) => p.evaluate((i) => { const s = document.getElementById("mapsvg").getBoundingClientRect(), r = S.mapData.rooms.find((x) => x.id === `vale:${i}`), z = S.view.scale; return { x: s.left + s.width / 2 + (r.x - S.view.x) * z, y: s.top + s.height / 2 - (r.y - S.view.y) * z, z }; }, id);
  const drag = async (a, c) => { await p.mouse.move(a.x, a.y); await p.mouse.down(); for (let i = 1; i <= 5; i++) await p.mouse.move(a.x + ((c.x - a.x) * i) / 5, a.y + ((c.y - a.y) * i) / 5); await p.mouse.up(); await settle(); };
  const rooms = () => p.evaluate(() => Object.fromEntries(S.mapData.rooms.map((r) => [r.id.split(":")[1], { at: [r.x, r.y], terrain: r.terrain, layer: r.layer, exits: r.exits.map((e) => `${e.dir}>${e.to.split(":")[1]}`).sort() }])));
  const tool = async (name) => { await p.click(`button:text-is("${name}")`); await settle(); };
  await settle(); out.start = await rooms(); out.fits = await p.evaluate(() => { const r = document.getElementById("mapsvg").getBoundingClientRect(); return r.bottom <= innerHeight && r.height > 300; });

  await tool("Link exit"); await drag(await at("c"), await at("d")); out.linked = await rooms(); // onto a room
  let c = await at("c"); await drag(c, { x: c.x, y: c.y - c.z }); out.grown = await rooms(); // onto an empty place
  await tool("Paint"); await p.selectOption("#paint-what", "layer"); await settle(); await p.selectOption("#paint-value", "underwater"); await drag(await at("a"), await at("c")); out.painted = await rooms();
  await tool("Select / move"); const a = await at("a"); const bb = await at("b");
  await p.keyboard.press("Escape"); await p.evaluate(() => { S.sel.clear(); }); await p.keyboard.down("Shift"); await p.mouse.click(a.x, a.y); await settle(); await p.mouse.click(bb.x, bb.y); await p.keyboard.up("Shift"); await settle();
  out.selected = await p.evaluate(() => [...S.sel].sort());
  await drag(a, { x: a.x, y: a.y + 2 * a.z }); out.moved = await rooms();
  const x = await at("a"); const y = await at("b"); await p.evaluate(() => { S.sel.clear(); renderMap(); }); await drag(x, y);
  out.asked = await p.locator("text=Move anyway").count(); await p.click("text=Cancel"); await settle(); out.kept = await rooms();
  await tool("Marker"); const m = await at("c"); await p.mouse.click(m.x, m.y); await p.fill("#mk-name", "The Oak"); await p.selectOption("#mk-kind", "landmark"); await p.click("text=Add marker"); await settle();
  out.markers = await p.evaluate(() => S.mapInfo.markers.map((k) => [k.name, k.kind, k.room])); out.drawn = await p.$$eval("svg .mark-t", (l) => l.length);
  for (const [t, k] of [["Check the map", "check"], ["Ways into other areas…", "ways"], ["Map spaces…", "spaces"]]) { await p.click("#map-more"); await p.click(`text=${t}`); await settle(); out[k] = await p.$eval('[role="dialog"]', (e) => e.innerText); await p.keyboard.press("Escape"); await settle(); }
  await p.click("#map-more"); await p.click("text=Copy this floor…"); await settle(); await p.click('[role="dialog"] button.primary'); await settle();
  out.floor = [await p.$eval("#floor", (e) => e.value), Object.keys(await rooms()).sort()];
  let n = 0; while (n < 30 && (await p.isEnabled("#btn-undo"))) { await p.click("#btn-undo"); n += 1; await settle(); }
  out.undone = n; await p.evaluate(() => { S.z = 0; return drawMap(true); }); await settle(); out.end = await rooms();
  await b.close(); process.stdout.write(JSON.stringify(out));
})().catch((e) => { process.stderr.write(String(e.stack || e)); process.exit(1); });
