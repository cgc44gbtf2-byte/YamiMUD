// The Studio's tab "Water, Air & Space" in a real browser (Playwright, if it
// is installed), against a running Studio. Prints what it shows as JSON for
// test/integration/test_environs_studio.rb.
"use strict";
const path = require("path");
let pw = null;
for (const p of [process.env.YAMIMUD_PLAYWRIGHT, "playwright", "playwright-core", ...(process.env.NODE_PATH || "").split(path.delimiter).filter(Boolean).map((d) => path.join(d, "playwright"))].filter(Boolean)) { try { pw = require(p); break; } catch (e) { /* the next */ } }
if (process.argv[2] === "available") { process.stdout.write(pw ? "yes" : "no"); process.exit(0); }

const out = { errors: [] };
(async () => {
  const { launch, context } = require("./browsers.js"); const b = await launch(pw);
  const p = await (await context(b, { viewport: { width: 1440, height: 900 } })).newPage();
  p.on("pageerror", (e) => out.errors.push(String(e.stack)));
  p.on("response", (r) => { if (r.status() >= 400 && r.status() !== 401 && r.status() !== 404) out.errors.push(`${r.status()} ${r.url()}`); });
  const settle = async () => { await p.waitForLoadState("networkidle"); await p.waitForTimeout(250); };
  const view = async (label) => { await p.click(`#view button:text-is("${label}")`); await settle(); };
  const text = () => p.$eval("#view", (e) => e.innerText);
  const shot = async (n) => { if (process.env.SHOTS) await p.screenshot({ path: path.join(process.env.SHOTS, `studio_${n}.png`) }); };
  await p.goto(process.argv[3]); await p.fill("#login-account", "Owner"); await p.fill("#login-password", "secret123"); await p.click("#login-submit");
  await p.waitForSelector("#tree .area, #tree li"); await p.evaluate(() => showTab("environs")); await settle();
  out.definitions = await text(); await p.click('summary:has-text("hulls (")'); await settle(); await shot("definitions");
  await view("Places"); await p.selectOption('#view select[aria-label="Area"]', "starport"); await settle(); out.places = await text(); await shot("places");
  await p.click('button[aria-label^="gravity of The Grey Crater"]'); await p.fill("#fm-value", "0.38"); await p.keyboard.press("Enter"); await settle(); out.changed = await p.$eval('button[aria-label^="gravity of The Grey Crater"]', (e) => e.innerText);
  await view("Equipment and vessels"); await p.click('button[aria-label="Edit saltmere:fins"]'); await p.fill('[role="dialog"] input[aria-label="Swimming speed ×"]', "1.8"); await shot("proto"); await p.click('[role="dialog"] button:text("Save to the draft")'); await settle(); out.protos = await text();
  await view("Preview"); await p.fill('#view input[aria-label="Room"]', "starport:crater"); await p.click('button:text("Work it out")'); await settle(); out.bare = await text();
  await p.fill('#view textarea[aria-label="Equipment"]', "starport:space_suit"); await p.click('button:text("Work it out")'); await settle(); out.suited = await text(); await shot("preview");
  await view("Live (admin)"); out.live = await text(); await shot("live");
  await view("Definitions"); await p.click('summary:has-text("atmospheres (")'); await p.click('details[open] >> button:text("+ new")'); await p.fill("#fm-id", "moon_dust"); await p.keyboard.press("Enter"); await settle();
  await p.evaluate(() => { if (document.querySelector('[role="dialog"]')) closeModal(); }); await p.evaluate(() => showTab("environs")); await settle(); out.record = await p.evaluate(() => ((S.envDefs.draft || {}).atmosphere || []).filter((x) => x.id === "moon_dust").map((x) => x.name.replace(/^./, (c) => c.toUpperCase()))[0]);
  await b.close(); process.stdout.write(JSON.stringify(out));
})().catch((e) => { process.stderr.write(String(e.stack || e)); process.exit(1); });
