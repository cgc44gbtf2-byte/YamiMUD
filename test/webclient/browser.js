// Runs the web client in a real browser (Playwright, if it is installed)
// against a server this script plays itself, message by message, and prints
// what the page shows as JSON for test/integration/test_webclient_browser.rb.
// The page and its files come from the engine at the address given.
"use strict";
const path = require("path");
let pw = null;
for (const p of [process.env.YAMIMUD_PLAYWRIGHT, "playwright", "playwright-core", ...(process.env.NODE_PATH || "").split(path.delimiter).filter(Boolean).map((d) => path.join(d, "playwright")), "/usr/lib/node_modules/playwright", "/usr/local/lib/node_modules/playwright"]) { if (!p) continue; try { pw = require(p); break; } catch (e) { /* the next place */ } }
if (process.argv[2] === "available") { process.stdout.write(pw ? "yes" : "no"); process.exit(0); }

const url = process.argv[3];
const out = {};

const HERO = (name) => [
  ["Yami.UI.Character", { name, key: name.toLowerCase(), game: "test" }], ["Char.Name", { name, fullname: name }],
  ["Char.Resources", { resources: [{ id: "health", name: "Health", abbrev: "HP", color: "red", value: 20, max: 100, per_second: 0.5 }, { id: "energy", name: "Energy", abbrev: "ENG", color: "cyan", value: 5, max: 50, per_second: 0 }, { id: "resolve", name: "Resolve", color: "green", value: 3, max: 3 }] }],
  ["Char.Stats", { stats: [{ id: "strength", name: "Might", abbrev: "MGT", natural: 10, effective: 12, natural_rank: "E", effective_rank: "D" }] }],
  ["Char.Techniques", { techniques: [{ name: "Heavy Strike", aliases: ["hs"], usable: true, ready: true, cooldown: 0 }, { name: "Shield Bash", aliases: [], usable: true, ready: false, cooldown: 9 }, { name: "Star Fall", aliases: [], usable: false, ready: false, cooldown: 0 }] }],
  ["Yami.UI.Techniques", { techniques: { "Heavy Strike": { kind: "attack", costs: { energy: 10 } }, "Shield Bash": { kind: "attack", costs: {}, cooldown: 10 }, "Star Fall": { kind: "attack", why: "you need a staff" } } }],
  ["Yami.UI.Commands", { commands: [["look", ["l"], "general", "look [target]"], ["inspect", [], "items", "inspect <item>"], ["say", [], "communication", "say <message>"], ["score", [], "character", "score"], ["flee", [], "combat", "flee"]] }],
  ["Yami.UI.Controls", { combat: [["Flee", "flee"]], companion: [["Follow", "companion follow {}"], ["Summon", "companion summon {}", "inactive"]], party: [], vehicle: [["Brake", "brake"]], mount: [["Dismount", "dismount"]], detail: ["compact", "standard"] }],
  ["Room.Info", { num: 1, name: "Hall", area: "Keep", exits: { n: 2, e: 3 } }],
  ["Yami.UI.Here", { area: "keep", name: "Keep", num: 1, room: "Hall", rooms: [{ n: 1, m: "Hall", e: { north: 2, east: 0 } }, { n: 2, m: "Tower", e: { south: 1 } }] }],
  ["Yami.UI.Room", { num: 1, things: [{ ref: "@aaaaaaaaaaaa", kind: "npc", name: "a guard", known: true, acts: [["Look", "look @aaaaaaaaaaaa"], ["Attack", "attack @aaaaaaaaaaaa"]] }] }],
  ["Yami.UI.Items", { set: [{ id: "i1", ref: "@bbbbbbbbbbbb", name: "a steel sword", qty: 1, rarity: "Rare", tier: 2, durability: [9, 12], category: "weapon", weight: 3, acts: [["Inspect", "inspect @bbbbbbbbbbbb"], ["Equip", "wear @bbbbbbbbbbbb"], ["Drop", "drop @bbbbbbbbbbbb"]] }], del: [] }],
  ["Char.Inventory", { items: [{ id: "i1", name: "a steel sword", qty: 1 }], encumbrance: { weight: 3, capacity: 50, state_name: "Unencumbered" } }]
];

const { KIND, ENGINE, launch, context } = require("./browsers.js");

(async () => {
  const b = await launch(pw);
  const fresh = async (options = {}) => {
    const ctx = await context(b, options.context || { viewport: options.viewport || { width: 1440, height: 900 } }, options.as); if (options.before) await ctx.addInitScript(options.before);
    const p = await ctx.newPage(); const s = { p, ctx, socks: [], got: [], errors: [], opened: 0 };
    p.on("pageerror", (e) => s.errors.push(String(e))); p.on("console", (m) => { if (m.type() === "error" && !/Viewport argument key .* ignored/.test(m.text())) s.errors.push(m.text()); }); // (WebKit does not know one word that is for Android's keyboard)
    p.on("request", (r) => { if (!r.url().startsWith(url) && !/^(data|blob):/.test(r.url())) s.errors.push(`outside request: ${r.url()}`); });
    if (options.lettersAfter) await p.route(/JetBrainsMono/, async (route) => { await new Promise((r) => setTimeout(r, options.lettersAfter)); s.late = (s.late || 0) + 1; await route.continue(); });
    await p.routeWebSocket(/.*/, (ws) => { s.opened += 1; s.ws = ws; ws.onMessage((m) => s.got.push(typeof m === "string" ? m : `> ${m.toString().replace(/\n$/, "")}`)); if (options.greet) options.greet(s); });
    // (the client keeps its parts to itself: the test asks for three of them by the end of the script)
    await p.route(/client\/client\.js/, async (route) => { const r = await route.fetch(); const text = await r.text(); await route.fulfill({ response: r, body: text.replace(/\}\)\(\);\s*$/, "window.parts = { Atlas, Big, Chat, Settings, $ };\n})();\n") }); });
    s.g = (n, d) => s.ws.send(`${n} ${JSON.stringify(d)}`);
    s.line = (t, tag) => { if (tag) s.g("Yami.UI.Line", tag); s.ws.send(Buffer.from(`${t}\r\n`)); };
    s.text = (sel) => p.$eval(sel, (e) => e.innerText.replace(/\s*\n\s*/g, " | ").trim());
    s.sent = (from) => s.got.slice(from).filter((x) => x.startsWith("> ")).map((x) => x.slice(2));
    s.play = async (name = "Mira") => { s.g("Yami.UI.Welcome", { v: 1, time: Date.now() / 1000, game: "Test Game", key: "test", terms: { inventory: "Satchel" }, tabs: { say: "roleplay", tell: "tells", chat: "general" }, themes: [{ id: "nebula", name: "Nebula", base: "science_fiction", text: { bcyan: "#70e0f0", cyan: "red" }, colors: { accent: "#66ccff", panel: "javascript:alert(1)" } }], theme: "nebula" }); for (const [n, d] of HERO(name)) s.g(n, d); await p.waitForTimeout(350); };
    s.wait = (ms) => p.waitForTimeout(ms);
    await p.goto(url); for (let i = 0; i < 100 && !s.got.some((x) => x.startsWith("Yami.UI.Hello")); i++) await p.waitForTimeout(50);
    return s;
  };

  // Does just so many characters fit on a line of the terminal as the server was told last?
  const told = (s) => JSON.parse(s.got.filter((x) => /^Yami\.UI\.(Hello|Size) /.test(x) && /"cols"/.test(x)).pop().replace(/^\S+ /, "")).cols;
  const fits = async (s) => {
    await s.p.evaluate(() => document.fonts.ready.then(() => 0)); await s.wait(400);
    return s.p.evaluate((n) => { const l = document.createElement("div"); l.className = "ln"; l.textContent = "0".repeat(n); const one = document.createElement("div"); one.className = "ln"; one.textContent = "0"; document.querySelector("#out").append(l, one); const same = l.getBoundingClientRect().height === one.getBoundingClientRect().height; l.textContent += "0"; const more = l.getBoundingClientRect().height > one.getBoundingClientRect().height; l.remove(); one.remove(); return [same, more]; }, told(s));
  };

  // -- signing in ------------------------------------------------------------------------------
  {
    const s = await fresh(); const { p } = s;
    // the engine's own logo while it goes by its name; a game's name otherwise
    const look = () => p.evaluate(() => ({ logo: !!document.querySelector("#signin .logo.word").getClientRects().length, gem: !!document.querySelector("#signin .logo.mark").getClientRects().length, theme: document.documentElement.dataset.theme, icon: document.querySelector("link[rel=icon]").href.length > 100 }));
    out.brand = {}; s.g("Char.Login.Default", {}); for (const [k, w] of [["own", { game: "YamiMUD", logo: "full", theme: "yamimud" }], ["longer", { game: "YamiMUD II", logo: "mark", theme: "yamimud" }], ["game", { game: "Test Game" }]]) { s.g("Yami.UI.Welcome", { v: 1, key: "test", ...w }); await s.wait(80); out.brand[k] = { ...await look(), title: await s.text("#signin-title") }; }
    s.g("Yami.UI.Welcome", { v: 1, game: "Test Game", key: "test", login: { new: true } }); s.g("Char.Login.Default", { type: ["password-credentials"] }); await s.wait(150);
    out.cols = JSON.parse(s.got.find((x) => x.startsWith("Yami.UI.Hello")).replace(/^\S+ /, "")).cols; out.cols_fit = await fits(s);
    { out.send_back = await p.evaluate(() => getComputedStyle(document.querySelector("#signin-form button[type=submit]")).backgroundColor); } out.signin_shown = await p.isVisible("#signin-form"); out.signin_focus = await p.evaluate(() => document.activeElement.id);
    await p.keyboard.type("mira"); await p.keyboard.press("Tab"); await p.keyboard.type("hunter22"); await p.keyboard.press("Enter"); await s.wait(150);
    out.credentials = s.got.find((x) => x.startsWith("Char.Login.Credentials")); out.pass_left = await p.inputValue("#si-pass");
    s.g("Char.Login.Result", { success: false, message: "Invalid credentials" }); await s.wait(100); out.signin_error = await s.text("#signin-note");
    s.g("Char.Login.Result", { success: true }); s.g("Yami.UI.Characters", { account: "mira", names: ["Mira", "Orin"] }); await s.wait(100);
    const n = s.got.length; await p.click("#signin-names button:text('Orin')"); await s.wait(80); out.character_chosen = s.sent(n);
    // a password typed at the terminal's own prompt
    s.g("Yami.UI.Line", { c: "ask" }); s.ws.send(Buffer.from("Choose a password: ")); await s.wait(120); out.asked = await p.evaluate(() => { const l = [...document.querySelectorAll("#out .ln")].pop(); return [l.textContent, l.getBoundingClientRect().height > 0]; });
    await s.play("Orin"); s.g("Yami.UI.Line", { c: "prompt" }); s.ws.send(Buffer.from("<HP 20/100> ")); await s.wait(120); out.prompted = [await s.text("#prompt"), (await s.text("#out")).includes("<HP")]; s.g("Yami.Input", { masked: true }); await s.wait(80); out.masked_field = await p.evaluate(() => document.activeElement.type);
    const k = s.got.length; await p.keyboard.type("topsecret1"); await p.keyboard.press("Enter"); s.g("Yami.Input", { masked: false }); await s.wait(80); out.masked_sent = s.sent(k);
    await p.fill("#cmd", "password old new"); await p.press("#cmd", "Enter"); await s.wait(100);
    out.after_mask = { text: /topsecret1|hunter22|password old/.test(await p.evaluate(() => document.body.innerText)), stored: /topsecret1|hunter22|password old/.test(await p.evaluate(() => JSON.stringify({ ...localStorage, ...sessionStorage }))) };
    out.signin_errors = s.errors; await s.ctx.close();
  }

  // -- the typeface arrives long after the connection: its letters have another width ---------------
  {
    const s = await fresh({ lettersAfter: 1500 });
    const first = told(s); await s.wait(1700); const fit = await fits(s);
    out.late = { first, then: told(s), fit, files: s.late || 0 }; out.late_errors = s.errors; await s.ctx.close();
  }

  // -- what is shown, and what can't be done through it -------------------------------------------
  {
    const s = await fresh(); const { p } = s; await s.play();
    out.top = await s.text("#top"); out.title = await p.title(); out.plain_bars = await s.text("#body-resources"); await p.click("#open-settings"); await p.click(".pref-tabs [data-p=combat]"); await p.click(".pref-body label:text('Percentages on bars')"); await p.keyboard.press("Escape"); await s.wait(80); out.resources = await s.text("#body-resources"); out.stats = await s.text("#body-stats");
    out.meter = await p.$eval("#body-resources [role=meter]", (e) => ({ now: e.getAttribute("aria-valuenow"), max: e.getAttribute("aria-valuemax"), text: e.getAttribute("aria-valuetext"), label: e.getAttribute("aria-label") }));
    out.term = await s.text("#panel-inventory h2"); out.accent = await p.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue("--accent").trim()); out.panel = await p.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue("--panel").trim());
    const evil = "<img src=x onerror=window.hit=1><script>window.hit=2</script>";
    s.ws.send("__proto__ {\"polluted\":1}"); s.ws.send("constructor {}"); s.ws.send("Yami.UI.Room not json"); s.ws.send("Yami.UI.Room null"); s.ws.send("Char.Stats [1,2]"); s.ws.send("Char.Resources {\"resources\":[null,5,{\"id\":\"__proto__\",\"value\":\"x\"}]}"); s.g("Yami.UI.Techniques", { techniques: { __proto__: 1, x: null } });
    s.g("Yami.UI.Room", { num: 1, things: [{ ref: "@cccccccccccc", kind: "npc", name: evil, known: true, acts: [[evil, "look @cccccccccccc\nquit"], ["Look", "look @cccccccccccc"]] }] });
    s.g("Comm.Channel.Text", { channel: "tell", talker: evil, text: `${evil} psst` }); s.g("Yami.UI.Items", { set: [{ id: "i1", ref: "@bbbbbbbbbbbb", name: evil, acts: [] }], del: [] });
    s.g("Char.Name", { name: "Mira", fullname: evil }); s.g("Yami.UI.Quests", { active: [{ id: "q", name: evil, summary: evil, objectives: [{ text: evil }] }], completed: [] }); s.line(`${evil} \x1b]8;;http://evil.example\x07link\x1b]8;;\x07 \x1b[31mred\x1b[0m \u202etxet`);
    await s.wait(400);
    out.injection = { hit: await p.evaluate(() => window.hit), polluted: await p.evaluate(() => ({}).polluted), images: await p.$$eval("img, script:not([src]), iframe, a[href^='http']", (l) => l.length), shown: (await s.text("#body-occupants")).includes("<img"), line: (await s.text("#out")).split(" | ").pop() };
    let n = s.got.length; await p.click("#body-occupants .person"); await p.click(".menu button >> nth=0"); await s.wait(80); out.act_one_line = s.sent(n);
    out.shown_errors = s.errors.slice(); await s.ctx.close();
  }

  // -- a fight in rounds, and the hotbar ----------------------------------------------------------
  {
    const s = await fresh(); const { p } = s; await s.play();
    const fight = (more) => s.g("Char.Combat", { engaged: true, mode: "rounds", round: 12, round_seconds: 4, target: { name: "a bandit", condition: "wounded", distance: "Close" }, action: { name: "Heavy Strike", phase: "preparing", stage: "preparing", rounds_left: 1, rounds: [2, 1, 1] }, queue: ["Shield Bash"], reactions: ["Parry"], cooldowns: { shield_bash: 9 }, cooldown_names: { shield_bash: "Shield Bash" }, ...more });
    out.fight_before = await p.isVisible("#fight"); fight({}); await s.wait(300); out.fight = await s.text("#fight"); out.target = await s.text("#body-target");
    fight({ round: 13, target: { name: "Grimjaw", condition: "wounded" }, boss: { name: "Grimjaw", label: "BOSS", rank: "boss", health: 40, phase: 2, phase_label: "Enraged", target: "Mira", notes: ["Stronger at night"] } }); await s.wait(300); out.boss = await s.text("#fight"); out.boss_target = await s.text("#body-target");
    const hot = () => p.$$eval("#hotbar .hot:not(.empty)", (l) => l.map((e) => e.getAttribute("aria-label"))); out.hot = await hot();
    for (const [k, t] of [["you_hit", "You hit"], ["hit_you", "It hits you"], ["companion", "Wolf bites"], ["ally", "Bram strikes"], ["heal", "You heal"], ["block", "Blocked"], ["dodge", "Dodged"], ["parry", "Parried"], ["interrupt", "Interrupted"], ["telegraph", "It draws breath"]]) s.line(t, { c: "combat", k }); s.line("A mighty blow", { c: "combat", k: "you_hit", crit: true });
    await s.wait(200); out.marks = await p.$$eval("#out .c-combat[data-mark]", (l) => l.map((e) => [e.dataset.mark, e.textContent])); out.mark_colours = new Set(await p.$$eval("#out .c-combat[data-mark]", (l) => l.map((e) => getComputedStyle(e, "::before").color))).size;
    await p.click("#chat-more"); await p.click(".menu button:text('Combat')"); await s.wait(80); out.combat_tab = await p.$$eval("#chat-list .msg", (l) => l.length);
    // keys: nothing while typing, the hotbar when not
    let n = s.got.length; await p.click("#cmd"); await p.keyboard.type("123"); await s.wait(60); out.typing_keys = { sent: s.sent(n), field: await p.inputValue("#cmd") };
    await p.fill("#cmd", ""); await p.keyboard.press("Escape"); n = s.got.length; await p.keyboard.press("1"); await s.wait(60); out.free_keys = s.sent(n);
    n = s.got.length; await p.click("#hotbar .hot >> nth=0"); await s.wait(60); out.hot_click = s.sent(n);
    // out of a fight, an attack goes at whoever is selected
    s.g("Char.Combat", { engaged: false }); await s.wait(150); out.fight_after = await p.isVisible("#fight"); await p.click("#body-occupants .person"); await p.keyboard.press("Escape"); await p.evaluate(() => document.activeElement.blur()); n = s.got.length; await p.keyboard.press("1"); await s.wait(60); out.aimed = s.sent(n);
    // what a line is about: a tab for each, out of the running text only if asked, answers always there
    { s.line("The quest log turns a page.", { c: "quest" }); s.line("Rain begins to fall.", { c: "environment" }); s.line("Plain words."); await s.wait(120); const tab = (t) => p.evaluate((x) => { const { Chat } = window.parts; Chat.show(x); return [...document.querySelectorAll("#chat-list .msg .said")].map((e) => e.textContent); }, t);
      const shown = async (w) => (await s.text("#out")).includes(w); out.feeds = { both: [await shown("turns a page"), await shown("Rain begins"), await shown("Plain words")], quests: await tab("quests"), world: await tab("world"), gameplay: (await tab("gameplay")).slice(-3) };
      await p.evaluate(() => { const { Settings } = window.parts; Settings.data.chat.routes.quest = "feed"; Settings.data.chat.routes.environment = "feed"; Settings.save("chat"); });
      s.line("A second page.", { c: "quest" }); s.line("Your quests: none.", { c: "quest", r: true }); s.line("Thunder rolls.", { c: "environment" }); await s.wait(150);
      out.feeds.apart = [await shown("A second page"), await shown("Your quests: none"), await shown("Thunder rolls")]; out.feeds.quests_after = await tab("quests"); await tab("all"); s.line("A third page.", { c: "quest" }); await s.wait(120); out.feeds.unread = await p.evaluate(() => document.querySelector("#tab-quests .count") && document.querySelector("#tab-quests .count").textContent); }
    out.fight_errors = s.errors.slice(); await s.ctx.close();
  }

  // -- dragging, by the mouse: techniques and items to the hotbar, from slot to slot, panels. Also where buttons cannot be dragged,
  //    without notifications, and where nothing may be stored or somebody wipes it meanwhile ----------------------------------------
  out.browser = { kind: KIND, version: b.version() }; out.others = {};
  for (const as of KIND === "chromium" ? ["chromium", "duckduckgo", "like-firefox", "nothing-stored"] : [KIND]) {
    const s = await fresh({ as, before: as === "nothing-stored" ? () => { for (const n of ["localStorage", "sessionStorage"]) Object.defineProperty(window, n, { get() { throw new DOMException("Access is denied for this document.", "SecurityError"); } }); } : null });
    const { p } = s; const o = (out.others[as] = {}); await s.play(); await s.wait(200);
    const arrived = async (is) => { for (let i = 0; i < 60 && !is(); i++) await s.wait(50); }; // (on a busy machine it takes longer)
    const middle = async (sel) => { const r = await p.locator(sel).first().boundingBox(); return [r.x + r.width / 2, r.y + r.height / 2]; };
    const drag = async (a, z, how = {}) => { const [x, y] = await middle(a); const [u, v] = await middle(z); await p.mouse.move(x, y); await p.mouse.down(); await p.mouse.move(x + 9, y + 3); await p.mouse.move((x + u) / 2, (y + v) / 2, { steps: 4 }); await p.mouse.move(u, v, { steps: 3 }); const seen = await p.evaluate(() => [document.querySelectorAll(".ghost").length, document.querySelectorAll(".over").length]); if (how.escape) await p.keyboard.press("Escape"); await p.mouse.up(); await s.wait(120); return seen; };
    const bar = () => p.$$eval("#hotbar .hot-page:not([aria-hidden=true]) .hot, #hotbar .hot", (l) => [...new Set(l)].slice(0, 9).map((e) => e.children[1].textContent));
    let n = s.got.length; o.before = await bar(); o.seen = await drag("#body-inventory .item", "#hotbar .hot >> nth=6"); o.item = await bar(); o.clicked = s.sent(n);
    await drag("#hotbar .hot >> nth=6", "#hotbar .hot >> nth=4"); o.moved = await bar(); await drag("#hotbar .hot >> nth=4", "#hotbar .hot >> nth=0", { escape: true }); o.escaped = await bar(); await drag("#hotbar .hot >> nth=4", "#top"); o.nowhere = await bar();
    n = s.got.length; await p.click("#hotbar .hot >> nth=4"); await s.wait(80); await arrived(() => s.sent(n).length); o.works = s.sent(n);
    const order = () => p.$$eval("#left > .panel, #right > .panel", (l) => l.map((e) => `${e.parentNode.id}:${e.dataset.panel}`)); const was = await order(); await drag("#panel-stats .fold", "#panel-map .fold"); const now = await order(); o.panel = [was.find((x) => x.endsWith(":stats")), now.find((x) => x.endsWith(":stats")), now.indexOf("right:map") - now.indexOf("right:stats")]; o.folded = await p.getAttribute("#panel-stats .fold", "aria-expanded");
    o.ghosts = await p.evaluate(() => document.querySelectorAll(".ghost, .over, .lifted").length + (document.body.className ? 1 : 0));
    await p.click("#open-settings"); await p.selectOption(".pref-body select", "minimalist"); await p.click(".pref-tabs [data-p=chat]"); o.desktop = await p.$$eval(".pref-body label", (l) => l.some((e) => /On my desktop/.test(e.textContent))); await p.keyboard.press("Escape"); o.theme = await p.evaluate(() => document.documentElement.dataset.theme);
    await p.click("#body-map button:text('Atlas')"); await s.wait(200); o.atlas = await p.isVisible(".atlas"); await p.keyboard.press("Escape");
    // what is stored is wiped while the page is open (DuckDuckGo's fire button), then the page is loaded anew
    await p.evaluate(() => { try { localStorage.clear(); sessionStorage.clear(); } catch (e) { /* nothing there */ } }); await p.fill("#cmd", "look"); await p.press("#cmd", "Enter"); await s.wait(80); await arrived(() => s.sent(0).at(-1) === "look"); o.after = s.sent(0).slice(-1); await p.reload(); await s.wait(300); s.g("Yami.UI.Welcome", { v: 1, game: "Test Game", key: "test", login: { new: true } }); s.g("Char.Login.Default", { type: ["password-credentials"] }); await s.wait(150); o.signin = await p.isEnabled("#signin-form button[type=submit]"); await s.play(); o.again = await p.evaluate(() => document.documentElement.dataset.theme);
    out[`${as}_errors`] = s.errors.slice(); await s.ctx.close();
  }

  // -- the command line ------------------------------------------------------------------------------
  {
    const s = await fresh(); const { p } = s; await s.play();
    await p.evaluate(() => 0); await p.click("#open-settings"); await p.click(".pref-tabs [data-p=words]");
    for (const [a, c] of [["gg", "say one $1; look; gg"], ["loop", "loop"]]) { await p.fill("[aria-label='New alias']", a); await p.fill("[aria-label='What it sends']", c); await p.click(".pref-body button.main"); await s.wait(60); }
    await p.fill("[aria-label='New alias']", "__proto__"); await p.fill("[aria-label='What it sends']", "x"); await p.click(".pref-body button.main"); await s.wait(60); out.bad_alias = await s.text(".pref-body [role=alert]"); await p.keyboard.press("Escape");
    let n = s.got.length; await p.fill("#cmd", "gg now"); await p.press("#cmd", "Enter"); await p.fill("#cmd", "loop"); await p.press("#cmd", "Enter"); await s.wait(150); out.alias = s.sent(n);
    await p.click("#cmd"); await p.keyboard.type("insp"); await s.wait(60); await p.keyboard.press("Tab"); await p.keyboard.type("ste"); await s.wait(60); await p.keyboard.press("Tab"); out.completed = await p.inputValue("#cmd");
    await p.fill("#cmd", "say first"); await p.press("#cmd", "Shift+Enter"); await s.wait(50); n = s.got.length; await p.keyboard.type("\nsecond"); await p.keyboard.press("Enter"); await s.wait(100); out.multi_enter = s.sent(n); await p.keyboard.press("Control+Enter"); await s.wait(500); out.multi_sent = s.sent(n);
    await p.fill("#cmd", ""); await p.keyboard.press("ArrowUp"); out.history = await p.inputValue("#cmd"); await p.fill("#cmd", "");
    // a flood: what a stuck key would send
    n = s.got.length; for (let i = 0; i < 80; i++) { await p.evaluate(() => { const c = document.getElementById("cmd"); c.value = "look"; document.getElementById("cmdform").requestSubmit(); }); } await s.wait(100); out.flood = s.sent(n).length;
    out.line_errors = s.errors.slice(); await s.ctx.close();
  }

  // -- the map: only what was sent; the server walks, the client asks for it and shows it ---------------
  {
    const s = await fresh(); const { p } = s; await s.play();
    await p.click("#body-map button:text('Places')"); await s.wait(80); out.places = await s.text("dialog"); let n = s.got.length; await p.click("dialog button:text('Tower')"); await s.wait(80); out.travel_ask = s.sent(n);
    n = s.got.length; const at = (k, room) => s.g("Yami.UI.Here", { area: "keep", name: "Keep", num: k, room, rooms: [{ n: k, m: room, e: {} }] }); const go = (d) => s.g("Yami.UI.Travel", { to: 9, name: "Tower", mode: "short", total: 3, ...d });
    go({ state: "walking", left: 3, steps: [["north", 2], ["portal", 3], ["up", 9]] }); await s.wait(80); out.travel_shown = await s.text("#body-map .map-info"); at(2, "Tower"); go({ state: "walking", left: 2 }); await s.wait(450); out.travel_left = await p.evaluate(() => window.parts.Atlas.ahead().map((x) => x[0])); at(5, "Elsewhere"); await s.wait(450); out.travel_quiet = s.sent(n);
    go({ state: "paused", left: 2, why: "you are in a fight" }); await s.wait(80); out.travel_paused = await s.text("#body-map .map-info"); await p.click("#body-map button:text('Go on')"); go({ state: "walking", left: 2 }); await s.wait(80); await p.click("#body-map button:text('Stop')"); await s.wait(60); out.travel_buttons = s.sent(n); s.g("Yami.UI.Travel", { state: "none" });
    // places in one spot, loops that do not close, other spaces: every room is somewhere, none on another
    out.placing = await p.evaluate(() => { const { Atlas, Big, $ } = window.parts;
      const rooms = [{ n: 1, e: { north: 2, east: 3 } }, { n: 2, e: { south: 1, east: 4 } }, { n: 3, e: { west: 1, east: 5 } }, { n: 4, e: { south: 5, east: 6 } }, { n: 5, e: { east: 1, climb: 7 } }, { n: 6, e: {} }, { n: 7, e: {} }, { n: 8, e: {} }, { n: 9, c: [0, 0, 0], e: {} }, { n: 10, c: [0, 0, 0], e: {} }, { n: 11, c: [0, 0, 0], p: "deep", e: {} }];
      Atlas.map({ area: "odd", name: "Odd", space: "odd", part: 1, parts: 1, rooms }); const a = Atlas.areas.get("odd"); const one = Atlas.sheet(a, "odd"); const two = Atlas.sheet(a, "deep");
      const before = [...one.pos].map(([k, v]) => [k, v.join()]); Atlas.put({ area: "odd", space: "odd" }, [{ n: 12, e: { west: 6 } }, { n: 6, e: { east: 12 } }]);
      return { all: one.pos.size, apart: new Set([...one.pos.values()].map((x) => x.join())).size, deep: [...two.pos.values()][0].join(), kept: before.every(([k, v]) => one.pos.get(k).join() === v), grown: one.pos.get(12)[0] - one.pos.get(6)[0], fixed: one.pos.get(9).join() };
    });
    // the atlas
    s.g("Yami.UI.Areas", { areas: [{ key: "keep", name: "Keep", rooms: 2, space: "keep", layer: "surface", zone: "vale" }, { key: "docks", name: "Docks", rooms: 1, space: "keep", layer: "surface", zone: "vale" }, { key: "far", name: "Far Isle", rooms: 1, space: "far", layer: "surface" }], zones: [{ key: "vale", level: "region", name: "The Vale", areas: 2 }], levels: [["region", "Region"], ["area", "Area"]], links: [["keep", "east", "docks", 1, 20, 0]], layers: [["surface", "Surface", "green"]], spaces: [{ id: "keep", name: "The Vale", floors: { 0: "Street" } }], markers: [["bank", "Bank", "\u00a4", "yellow"]], overlays: [["danger", "Dangers", 0, "what is dangerous"]] });
    s.g("Yami.UI.Places", { marks: [{ n: 2, m: "my <b>tower</b>", in: "Tower", a: "keep" }], bookmarks: [], notes: [{ n: 2, m: "Tower", t: "windy" }], routes: [{ m: "home", to: [1] }] }); at(1, "Hall"); s.g("Yami.UI.Map", { area: "keep", name: "Keep", space: "keep", layer: "surface", part: 1, parts: 1, tones: { Stone: "white" }, rooms: [{ n: 1, m: "Hall", t: "Stone", e: { north: 2, east: 20 }, a: { east: "docks" } }, { n: 2, m: "Tower", t: "Stone", e: { south: 1, up: 0 }, k: [["bank", "The Bank"]], w: ["south"] }] }); await s.wait(100);
    await p.click("#body-map button:text('Atlas')"); await s.wait(250); out.atlas_open = await p.isVisible(".atlas"); n = s.got.length;
    out.atlas = {}; for (const m of ["local", "area", "region", "world", "transport", "territory"]) { await p.click(`.atlas [data-mode=${m}]`); await s.wait(120); out.atlas[m] = { drawn: await p.evaluate(() => { const { Atlas, Big, $ } = window.parts; const c = $("atlas-canvas"); const d = c.getContext("2d").getImageData(0, 0, c.width, c.height).data; let k = 0; for (let i = 3; i < d.length; i += 40) if (d[i]) k += 1; return k > 20; }), crumbs: await s.text(".atlas .crumbs"), rooms: await p.evaluate(() => { const { Big } = window.parts; return Big.graph() ? (Big.spots || []).length : (Big.view.shown || []).length; }) }; }
    out.atlas_asked = s.got.slice(n).filter((x) => x.startsWith("Yami.UI."));
    await p.click(".atlas [data-mode=area]"); await p.click(".atlas-side .picks button:has-text('my ')"); await s.wait(100); out.atlas_room = await s.text(".atlas-side section >> nth=0"); n = s.got.length;
    await p.selectOption(".atlas-side select", "safe"); await s.wait(80); const ask = s.got.slice(n).find((x) => x.startsWith("Yami.UI.Route")); out.route_ask = ask.replace(/"id":\d+,?/, ""); const id = JSON.parse(ask.slice(ask.indexOf(" "))).id;
    s.g("Yami.UI.Route", { id: id - 1, to: 2, error: "an older answer" }); s.g("Yami.UI.Route", { id, to: 2, name: "Tower", steps: [["north", 2]], rooms: 1, seconds: 4, mode: "safe", tolls: "2 crowns", use: { Stamina: 1 }, dangers: [[2, "thorns"]] }); await s.wait(100); out.route_shown = await s.text(".atlas-side dl.facts");
    n = s.got.length; await p.click(".atlas-side button.main:text('Travel')"); await s.wait(60); out.atlas_travel = s.sent(n);
    n = s.got.length; await p.selectOption(".atlas-row select[aria-label=Overlay]", "danger"); await s.wait(60); out.overlay_ask = s.got.slice(n).find((x) => x.startsWith("Yami.UI.Overlay")); s.g("Yami.UI.Overlay", { overlay: "danger", name: "Dangers", area: "keep", legend: [{ l: "thorns", c: "bred", p: "crossed" }], rooms: { 2: 0 } }); await s.wait(80); await p.click(".atlas .legend summary"); await s.wait(60); out.legend = await s.text(".atlas .legend");
    s.g("Yami.UI.Found", { q: "tow", rooms: [{ n: 2, m: "Tower", area: "keep", in: "Keep" }] }); await s.wait(80); out.found = await s.text(".atlas-side section >> nth=1");
    s.g("Yami.UI.Forget", { rooms: [2] }); await s.wait(80); out.forgotten = await p.evaluate(() => { const { Atlas } = window.parts; return [Atlas.find(2), Atlas.chosen, Atlas.find(1).exits[0][1]]; });
    // two fingers, a wheel, a drag, the keyboard
    out.moves = await p.evaluate(async () => { const { Atlas, Big, $ } = window.parts; const c = $("atlas-canvas"); Big.set("area"); Big.fit(); await new Promise((r) => setTimeout(r, 60)); const z0 = Big.zoomNow; const ev = (t, id, x, y) => { const e = new PointerEvent(t, { pointerId: id, clientX: c.getBoundingClientRect().left + x, clientY: c.getBoundingClientRect().top + y, bubbles: true }); c.setPointerCapture = () => {}; c.dispatchEvent(e); }; ev("pointerdown", 1, 200, 200); ev("pointerdown", 2, 300, 200); ev("pointermove", 2, 600, 200); ev("pointermove", 2, 400, 200); const z1 = Big.zoomNow; ev("pointerup", 2, 400, 200); ev("pointerup", 1, 200, 200); const pan = Big.view.pan.slice(); ev("pointerdown", 3, 100, 100); ev("pointermove", 3, 160, 130); ev("pointerup", 3, 160, 130); const moved = [Big.view.pan[0] - pan[0], Big.view.pan[1] - pan[1]]; c.dispatchEvent(new KeyboardEvent("keydown", { key: "ArrowLeft", bubbles: true })); return { pinched: z1 < z0 * 0.6, moved, key: Big.view.pan[0] - pan[0] - 60 }; });
    out.atlas_injected = await p.$$eval(".atlas b", (l) => l.filter((e) => /tower/.test(e.textContent)).length); await p.keyboard.press("Escape"); await s.wait(80); out.atlas_closed = !(await p.isVisible(".atlas").catch(() => false));
    // thousands of rooms
    out.big_map = await p.evaluate(async () => { const { Atlas, Big, $ } = window.parts; const rooms = Array.from({ length: 3000 }, (_, i) => ({ n: i + 1000, m: `Room ${i}`, t: "Stone", e: { ...(i % 60 ? { west: i + 999 } : {}), ...(i % 60 < 59 && i < 2999 ? { east: i + 1001 } : {}), ...(i >= 60 ? { south: i + 940 } : {}), ...(i < 2940 ? { north: i + 1060 } : {}) } })); for (let i = 0; i < 15; i++) Atlas.map({ area: "huge", name: "Huge", space: "huge", part: i + 1, parts: 15, rooms: rooms.slice(i * 200, i * 200 + 200) }); Big.open(); Big.view.look("huge"); const t0 = performance.now(); Big.view.fit(); Big.view.draw(); const first = performance.now() - t0; const t1 = performance.now(); for (let i = 0; i < 10; i++) { Big.view.pan[0] += 5; Big.view.draw(); } const each = (performance.now() - t1) / 10; const n2 = Big.view.sheet.pos.size; Big.box.close(); return { rooms: n2, first, each }; });
    out.map_label = await p.getAttribute("#map-canvas", "aria-label"); out.map_errors = s.errors.slice(); await s.ctx.close();
  }

  // -- settings kept for each character; another character sees nothing of the last ------------------------
  {
    const s = await fresh(); const { p } = s; await s.play();
    // the plain colours of text already on the screen are the theme's
    const ink = () => p.$$eval("#out span", (l) => { const e = l.find((x) => x.textContent === "The Vault"); return e && getComputedStyle(e).color; });
    s.line("\u001b[96mThe Vault\u001b[0m"); await s.wait(120); out.inks = [await ink()];
    await p.click("#open-settings"); out.themes = await p.$$eval(".pref-body select >> nth=0 >> option", (l) => l.map((o) => o.textContent)).catch(() => null) || await p.$eval(".pref-body select", (e) => [...e.options].map((o) => o.textContent));
    await p.selectOption(".pref-body select", "high_contrast"); await p.keyboard.press("Escape"); out.theme_a = await p.evaluate(() => document.documentElement.dataset.theme); out.inks.push(await ink());
    s.line("Mira's private words"); s.g("Comm.Channel.Text", { channel: "tell", talker: "Bram", text: "Bram tells you, 'hidden thing'" }); s.g("Char.Vehicle", { id: "v1", name: "a jeep", state: "running", resources: { fuel: [5, 10] }, crew: {}, components: [], weapons: [] }); await s.wait(200); out.vehicle_shown = await p.isVisible("#panel-vehicle");
    s.g("Yami.UI.Character", { name: "Orin", key: "orin", game: "test" }); s.g("Char.Name", { name: "Orin", fullname: "Orin" }); await s.wait(250); out.switched = { who: await s.text("#who"), left: (await p.evaluate(() => document.body.innerText + document.getElementById("stash").textContent)).match(/private words|hidden thing|steel sword|a guard|Health|jeep/), vehicle: await p.isVisible("#panel-vehicle") };
    await p.click("#open-settings"); await p.selectOption(".pref-body select", "minimalist"); await p.keyboard.press("Escape"); await p.reload(); await s.wait(300); await s.play("Mira"); out.theme_back = await p.evaluate(() => document.documentElement.dataset.theme);
    await p.click("#panel-map .move"); await p.click(".menu button:text('Hide')"); await s.wait(80); out.hidden = await p.isVisible("#panel-map"); await p.click("#panel-stats .move"); await p.click(".menu button:text('Move to the right side')"); await s.wait(80); out.moved = await p.$eval("#panel-stats", (e) => e.parentNode.id);
    await p.click("#open-settings"); await p.click("button:text('Reset to default')"); await p.click("button:text('Yes, reset them all')"); await s.wait(100); await p.keyboard.press("Escape"); out.reset = { theme: await p.evaluate(() => document.documentElement.dataset.theme), map: await p.isVisible("#panel-map"), stats: await p.$eval("#panel-stats", (e) => e.parentNode.id) };
    out.settings_errors = s.errors.slice(); await s.ctx.close();
  }

  // -- places and vessels --------------------------------------------------------------------------------
  {
    const s = await fresh(); const { p } = s; await s.play(); const e = (out.env = {});
    const seen = () => p.isVisible("#panel-environment");
    s.g("Char.Environment", { type: "surface", name: "Open land", medium: "ground", temperature: 15, plain: true }); await s.wait(120); e.plain = await seen();
    s.g("Char.Environment", { type: "underwater", name: "Under water", medium: "underwater", temperature: 9.2, pressure: 4.1, depth: 31, current: ["east", 3], breathing: "supply", supply: { name: "an air tank", seconds: 300, of: 900 },
      exposures: [{ id: "cold_water", name: "Cold water", strength: 2.4, level: 0 }, { id: "radiation", name: "Radiation", level: 12, fading: true }], ways: [{ id: "dive", name: "Diving", here: true }, { id: "fly", name: "Flying", here: false }], warnings: ["Pressure: 4.1 atm"] });
    await s.wait(150); e.deep = await s.text("#panel-environment"); e.shown = await seen();
    s.g("Char.Environment", { type: "space", name: "In <b>space</b>", medium: "space", temperature: -150, pressure: 0, gravity: 0, oxygen: 0, radiation: 2, breathing: "none", exposures: "x", ways: null }); await s.wait(120); e.space = await s.text("#panel-environment");
    s.g("Char.Vehicle", { id: "v2", name: "the submarine", state: "running", resources: {}, crew: {}, components: [], weapons: [], environment: { hull: { name: "Submarine", max_depth: 400 }, outside: { medium: "underwater", depth: 120 }, heading: "north",
      life_support: { state: "reserve", level: 50, reserve: 240 }, flooding: 12.5, list: 6, anchored: false, compartments: [{ name: "engine room", breach: 1, water: 40, pressure: 1, oxygen: 80 }], drive: "Jump drive" } }); await s.wait(150);
    e.vessel = await s.text("#panel-vehicle dl"); s.g("Char.Vehicle", { id: "v1", name: "a jeep", state: "running", resources: {}, crew: {}, components: [], weapons: [] }); await s.wait(120); e.jeep = await s.text("#panel-vehicle");
    s.g("Char.Environment", { plain: true, name: "Open land" }); await s.wait(120); e.again = await seen(); out.env_errors = s.errors.slice(); await s.ctx.close();
    // a layout saved by an older client, which had no such panel, gets it where a new one has it
    const o = await fresh(); await o.p.evaluate(() => { localStorage.setItem("yami.test.mira.layout", JSON.stringify({ left: ["stats", "resources", "effects", "equipment", "inventory"], right: ["map", "target", "occupants", "party", "companions", "vehicle", "journal"], hidden: ["techniques", "wallet"] })); });
    await o.p.reload(); await o.wait(300); await o.play("Mira"); e.old = await o.p.evaluate(() => JSON.parse(localStorage.getItem("yami.test.mira.layout")).left.includes("environment") || document.querySelector("#panel-environment").parentNode.id); await o.ctx.close();
  }

  // -- losing the connection ------------------------------------------------------------------------------
  {
    const s = await fresh(); const { p } = s; await s.play(); s.g("Yami.UI.Resume", { key: "K".repeat(43) }); s.line("before the cut"); await s.wait(150); await p.fill("#cmd", "look"); await p.press("#cmd", "Enter"); await s.wait(80);
    let n = s.got.length; await s.ws.close(); await s.wait(200); out.cut = await s.text("#link"); await p.fill("#cmd", "quit"); await p.press("#cmd", "Enter"); out.kept = await p.inputValue("#cmd"); await s.wait(2600);
    out.reopened = s.opened; out.replayed = s.sent(n); out.hello = s.got.slice(n).find((x) => x.startsWith("Yami.UI.Hello")); out.key_stored = await p.evaluate(() => /K{43}/.test(JSON.stringify({ ...localStorage, ...sessionStorage }) + document.documentElement.outerHTML));
    s.line("Greeting and menu"); s.g("Yami.UI.Resumed", { ok: true }); await s.play(); await s.wait(100); const t = await s.text("#out"); out.back = { menu: t.includes("Greeting and menu"), before: t.split("before the cut").length - 1, people: await p.$$eval("#body-occupants .person", (l) => l.length), who: await s.text("#who") };
    s.g("Yami.UI.Closed", { reason: "Taken over by another connection." }); await s.wait(50); const opened = s.opened; await s.ws.close(); await s.wait(2500); out.closed = { again: s.opened - opened, note: await s.text("#signin-note"), who: await s.text("#who") };
    out.connection_errors = s.errors.filter((e) => !/WebSocket/.test(e)); await s.ctx.close();
  }

  // -- a long evening ---------------------------------------------------------------------------------------
  {
    const s = await fresh(); const { p } = s; await s.play(); await p.evaluate(() => { window.first = document.querySelector("#body-resources .bar"); window.changed = 0; new MutationObserver((l) => { window.changed += l.length; }).observe(document.getElementById("body-stats"), { childList: true, subtree: true, characterData: true, attributes: true }); });
    const t0 = Date.now();
    for (let i = 0; i < 20000; i++) { s.line(`\x1b[32mYou hit the bandit for ${i}\x1b[0m`, { c: "combat", k: "you_hit" }); if (i % 20 === 0) s.g("Char.Vitals", { health: i % 100, health_max: 100, energy: i % 50, energy_max: 50 }); if (i % 200 === 0) { s.g("Comm.Channel.Text", { channel: "chat", talker: "Bram", text: `[Chat] Bram: ${i}` }); await s.wait(0); } }
    await p.waitForFunction(() => document.getElementById("out").innerText.includes("for 19999"), null, { timeout: 60000 });
    out.long = { ms: Date.now() - t0, lines: await p.$eval("#out", (e) => e.childElementCount), chat: await p.$$eval("#chat-list .msg", (l) => l.length), same_bar: await p.evaluate(() => window.first === document.querySelector("#body-resources .bar")), stats_touched: await p.evaluate(() => window.changed), nodes: await p.evaluate(() => document.querySelectorAll("*").length) };
    const big = Array.from({ length: 400 }, (_, i) => ({ id: `b${i}`, name: `a thing ${i}`, qty: 1 })); const t1 = Date.now(); s.g("Char.Inventory", { items: big, encumbrance: {} }); s.g("Yami.UI.Map", { area: "keep", name: "Keep", part: 1, parts: 1, rooms: Array.from({ length: 400 }, (_, i) => ({ n: 100 + i, m: `Room ${i}`, c: [i % 20, Math.floor(i / 20), 0], e: {} })) }); await p.waitForFunction(() => document.querySelectorAll("#body-inventory .item").length >= 100); out.long.big_ms = Date.now() - t1; out.long.items_drawn = await p.$$eval("#body-inventory .item", (l) => l.length);
    out.long_errors = s.errors.slice(); await s.ctx.close();
  }

  // -- fields that one touches: under 16 px Safari enlarges the page -----------------------------------------------
  {
    out.tiny_fields = {};
    for (const [name, size] of [["phone", { width: 390, height: 844 }], ["tablet", { width: 834, height: 1112 }], ["tablet on its side", { width: 1194, height: 834 }]]) {
      const s = await fresh({ context: { viewport: size, hasTouch: true, isMobile: true } }); const { p } = s; await s.play();
      await p.evaluate(() => document.getElementById("open-settings").click()); await s.wait(100);
      out.tiny_fields[name] = await p.evaluate(() => (!matchMedia("(hover: none) and (pointer: coarse)").matches ? "not touched" : [...document.querySelectorAll("input:not([type=checkbox], [type=range], [type=color]), textarea, select")].filter((e) => parseFloat(getComputedStyle(e).fontSize) < 16).map((e) => `${e.id || e.getAttribute("aria-label") || e.tagName} ${getComputedStyle(e).fontSize}`)));
      await s.ctx.close();
    }
  }

  // -- small screens, the keyboard, names for everything, contrast ----------------------------------------------
  {
    const s = await fresh({ context: { ...pw.devices["iPhone 13"], defaultBrowserType: undefined } }); const { p } = s; await s.play(); await p.evaluate(() => document.activeElement.blur()); await s.wait(150);
    const inside = () => p.evaluate(() => { const c = document.getElementById("cmd").getBoundingClientRect(); const o = document.getElementById("out").getBoundingClientRect(); return { wide: document.documentElement.scrollWidth <= window.innerWidth, input: c.top >= 0 && c.bottom <= window.innerHeight, text: Math.round(o.height), width: Math.round(o.width) === window.innerWidth }; });
    out.phone = await inside(); out.phone_small = await p.$$eval("button", (l) => l.filter((e) => e.offsetParent && !e.closest("dialog") && (e.offsetHeight < 34 || e.offsetWidth < 28) && !e.classList.contains("dot") && !e.classList.contains("mini")).map((e) => `${e.id || e.className}:${e.textContent.slice(0, 12)} ${e.offsetWidth}x${e.offsetHeight}`));
    let n = s.got.length; await p.tap("#movepad button[data-dir=north]"); await s.wait(60); out.pad = s.sent(n); out.pad_shut = await p.getAttribute("#movepad button[data-dir=west]", "aria-label");
    out.views = {}; for (const v of ["character", "items", "journal", "map", "people", "chat"]) { if (["items", "journal"].includes(v)) await p.tap(`#sheet-tabs [data-page=${v}]`); else await p.tap(`#nav [data-view=${v}]`); await s.wait(120); out.views[v] = await p.evaluate(() => ({ panels: [...document.querySelectorAll("#sheet .panel")].filter((e) => e.offsetParent).map((e) => e.dataset.panel), chat: !!document.getElementById("chat").offsetParent, wide: document.documentElement.scrollWidth <= window.innerWidth, input: document.getElementById("cmd").getBoundingClientRect().bottom <= window.innerHeight })); }
    await p.tap("#nav [data-view=game]"); await s.wait(80); await p.$eval("#hot-pages", (e) => { e.scrollLeft = e.clientWidth; }); await s.wait(350); out.swiped = await p.$$eval("#hot-dots .dot", (l) => l.findIndex((e) => e.getAttribute("aria-current")));
    // the on-screen keyboard takes the lower half
    await p.setViewportSize({ width: 390, height: 360 }); await p.tap("#cmd"); s.line("the newest line"); await s.wait(350); out.keyboard = await inside(); out.keyboard.newest = await p.evaluate(() => { const o = document.getElementById("out").getBoundingClientRect(); const l = document.getElementById("out").lastElementChild.getBoundingClientRect(); return l.bottom <= o.bottom + 1 && l.top >= o.top; });
    out.phone_errors = s.errors.slice(); await s.ctx.close();
    const d = await fresh(); await d.play(); await d.p.evaluate(() => document.querySelector(".skip").focus());
    const seen = []; const tab = ENGINE === "webkit" && process.platform === "darwin" ? "Alt+Tab" : "Tab"; /* (on a Mac, Safari goes only to fields with Tab alone) */ for (let i = 0; i < 90; i++) { await d.p.keyboard.press(tab); const x = await d.p.evaluate(() => { const e = document.activeElement; const c = getComputedStyle(e); return { id: e.id, in: (e.closest("section, aside, header, form, nav") || {}).id || "", ring: (c.outlineStyle !== "none" && parseFloat(c.outlineWidth) >= 2) || (e.matches("input, textarea") && parseFloat(c.borderTopWidth) >= 1 && c.borderTopColor === (() => { const m = document.createElement("i"); m.style.color = "var(--focus)"; document.body.append(m); const v = getComputedStyle(m).color; m.remove(); return v; })()) }; }); seen.push(x); if (x.id === "chat-list") break; } out.tab = { reached: [...new Set(seen.map((x) => x.in))], cmd: seen.some((x) => x.id === "cmd"), rings: seen.filter((x) => x.id !== "" && !x.ring).map((x) => x.id) };
    const names = (q) => d.p.$$eval(q, (l) => l.filter((e) => e.offsetParent && !(e.getAttribute("aria-label") || e.textContent.trim() || (e.labels && e.labels.length) || e.getAttribute("title"))).map((e) => e.outerHTML.slice(0, 120))); out.unnamed = await names("button, input, select, textarea, canvas, [role=meter]");
    await d.p.click("#open-settings"); for (const pg of ["look", "text", "combat", "keys", "chat", "words", "map", "logs", "access"]) { await d.p.click(`.pref-tabs [data-p=${pg}]`); out.unnamed.push(...await names("dialog button, dialog input, dialog select")); } await d.p.click(".pref-tabs [data-p=look]");
    out.contrast = {}; for (const th of ["yamimud", "dark_fantasy", "classic_terminal", "high_contrast", "science_fiction", "minimalist"]) { await d.p.selectOption(".pref-body select", th); out.contrast[th] = await d.p.evaluate(() => { const v = (n) => getComputedStyle(document.documentElement).getPropertyValue(`--${n}`).trim(); const l = (c) => { const f = (i) => { const x = parseInt(c.slice(i, i + 2), 16) / 255; return x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4; }; return 0.2126 * f(1) + 0.7152 * f(3) + 0.0722 * f(5); }; const r = (a, b) => { const [x, y] = [l(v(a)), l(v(b))].sort((p, q) => q - p); return Math.round(((x + 0.05) / (y + 0.05)) * 10) / 10; }; return Math.min(r("text", "panel"), r("text", "surface"), r("muted", "panel"), r("muted", "surface"), r("accent", "panel"), r("accent-text", "accent"), r("button-text", "button"), r("link", "terminal"), r("terminal-text", "terminal"), r("good", "panel"), r("bad", "panel"), r("warn", "panel"), r("text", "raised"), r("focus", "surface")); }); }
    await d.p.click(".pref-tabs [data-p=access]"); await d.p.selectOption(".pref-body select >> nth=1", "reduce"); await d.p.keyboard.press("Escape"); out.motion = await d.p.$eval("#body-resources .fill", (e) => getComputedStyle(e).transitionDuration + getComputedStyle(e).transitionProperty);
    out.live = await d.p.evaluate(() => [document.getElementById("out").getAttribute("role"), document.getElementById("say-now").getAttribute("aria-live")]); out.access_errors = d.errors.slice(); await d.ctx.close();
  }
  await b.close();
  process.stdout.write(JSON.stringify(out));
})().catch((e) => { process.stderr.write(String(e.stack || e)); process.stdout.write(JSON.stringify(out)); process.exit(1); });
