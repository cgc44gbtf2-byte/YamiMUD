// Puts the parts together: the top line, the fight, the settings, small
// screens.

const Top = {
  start() {
    Bus.on("connection", (c) => { this.c = c; this.draw(); });
    Bus.on("ping", () => this.draw());
    Bus.on("state", (p) => { if (["all", "room", "who"].includes(p)) Frame.ask("top", () => this.draw()); });
    Bus.on("character", () => this.draw());
    setInterval(() => { if (this.c && this.c.state === "waiting" && this.c.detail > 0) { this.c.detail -= 1; this.draw(); } }, 1000);
    $("open-settings").addEventListener("click", () => Prefs.open());
    $("open-panels").addEventListener("click", () => this.panels());
  },
  draw() {
    const me = State.me; const c = this.c || { state: "off" };
    setText($("who"), me.playing ? me.title || me.name : ""); setText($("where"), me.info.name ? `${me.info.name}${me.info.area ? ` \u00b7 ${me.info.area}` : ""}` : "");
    const ms = Net.ping;
    const words2 = { open: ms === null ? "Connected" : `${ms} ms`, connecting: "Connecting\u2026", reconnecting: "Reconnecting\u2026", waiting: `Connection lost; trying again in ${c.detail || 0}s`, closed: "Disconnected", off: "Not connected" }[c.state];
    setText($("link"), words2); setAttr($("link"), "title", c.state === "open" ? "Connected; the time a message takes there and back" : null); setAttr($("link"), "aria-label", c.state === "open" ? `Connected${ms === null ? "" : `, ${ms} milliseconds`}` : null); $("link").className = `link is-${c.state}${ms > 400 ? " slow" : ""}`;
    toggle($("app"), "offline", c.state !== "open"); setText($("open-settings"), Settings.term("settings"));
  },
  panels() {
    const l = Settings.data.layout;
    const box = h("div", { class: "menu" });
    const draw = () => { clear(box); add(box, PANELS.map((id) => { const s = Panels.side(id); return h("label", { class: "check" }, h("input", { type: "checkbox", checked: s !== "hidden", change: (e) => { Panels.move(id, e.target.checked ? (DEFAULTS.layout.left.includes(id) ? "left" : "right") : "hidden"); } }), Panels.title(id)); })); };
    draw();
    const sw = (key, text) => h("label", { class: "check" }, h("input", { type: "checkbox", checked: l[key], change: (e) => { l[key] = e.target.checked; Settings.save("layout"); Chat.redraw(); } }), text);
    Dialog.open("Panels", [box, h("hr"), sw("leftOpen", "Left side"), sw("rightOpen", "Right side"), sw("chat", "Communication"), sw("events", "Event log"),
      h("label", { class: "check" }, h("input", { type: "checkbox", checked: Settings.data.bars.shown, change: (e) => { Settings.data.bars.shown = e.target.checked; Settings.save("bars"); } }), "Hotbar")], { class: "small" });
  }
};

// The fight, above the hotbar: the round and how long until the next, what
// you are doing and in which part of it, what comes next, what you can answer
// with, your target. All as the server sends it (Char.Combat).
const Fight = {
  start() {
    this.box = $("fight");
    add(this.box, [h("div", { class: "f-round" }, h("strong"), h("span", { class: "track", "aria-hidden": "true" }, h("span", { class: "fill" })), h("span", { class: "k" })), h("dl", { class: "f-facts" }), h("div", { class: "f-foe" })]);
    this.foe = this.box.children[2].appendChild(bar());
    Bus.on("state", (p) => { if (p === "combat" || p === "all") { Frame.ask("fight", () => this.draw()); this.news(); } });
    setInterval(() => { if (State.me.combat.engaged) this.beat(); }, 200);
  },
  // Important moments, said aloud.
  news() {
    const c = State.me.combat; const was = this.was || {};
    if (c.engaged && !was.engaged) { announce("A fight begins.", true); if (Hotbar.phone() && !Hotbar.view) setTimeout(() => Hotbar.go(1), 60); }
    if (!c.engaged && was.engaged) { announce("The fight is over."); if (Hotbar.phone() && Hotbar.view) setTimeout(() => Hotbar.go(0), 60); }
    if (c.boss && was.phase !== undefined && c.boss.phase !== was.phase && c.boss.phase) announce(`${c.boss.name}: phase ${c.boss.phase}`, true);
    this.was = { engaged: c.engaged, phase: c.boss ? c.boss.phase : undefined };
  },
  beat() {
    const c = State.me.combat; if (!c.seconds) return;
    const left = clamp(c.seconds - (Date.now() / 1000 - c.since), 0, c.seconds);
    const r = this.box.firstElementChild; r.children[1].firstChild.style.width = `${100 - (100 * left) / c.seconds}%`; setText(r.children[2], left > 0 ? `next in ${Math.ceil(left)}s` : "now");
  },
  stage(a) { const s = a.stage || a.phase || ""; return { preparing: "Preparation", windup: "Preparation", prepare: "Preparation", executing: "Execution", active: "Execution", recovering: "Recovery", recovery: "Recovery" }[s] || words(s); },
  draw() {
    const c = State.me.combat;
    this.box.hidden = !c.engaged; toggle($("app"), "fighting", c.engaged); if (!c.engaged) return;
    const r = this.box.firstElementChild; const rounds = c.round > 0;
    setText(r.firstChild, rounds ? `${Settings.term("round").toUpperCase()} ${c.round}` : { tactical: "TACTICAL FIGHT", turns: "TURN FIGHT", turn: "TURN FIGHT", realtime: "FIGHT", action: "FIGHT" }[c.mode] || "FIGHT");
    r.children[1].hidden = r.children[2].hidden = !c.seconds; this.beat();
    const a = c.action;
    // (rounds: how many the preparation, the action and the recovery take)
    const of = a && a.rounds ? num(a.rounds[{ Execution: 1, Recovery: 2 }[this.stage(a)] || 0]) : 0; const done = clamp(of - num(a && a.rounds_left), 0, of);
    const broken = c.last && /interrupt|stagger|broken|fail/i.test(c.last.result || "");
    const facts = [["Current action", a ? a.name : "None"], ["Stage", a ? `${this.stage(a)}${of ? ` ${done}/${of}` : a.progress !== undefined ? ` ${Math.round(a.progress)}%` : ""}` : ""], ["Next action", c.queue.join(", then ")], ["Reaction", c.reactions.join(", ")],
      ["Last", broken ? `${c.last.name}: ${c.last.result}` : ""], ["Fighting as", c.controlling]].filter((f) => f[1]);
    keyed(this.box.children[1], facts, (f) => f[0], (f) => h("div", { "data-f": f[0].toLowerCase().replace(/ /g, "-") }, h("dt", {}, f[0]), h("dd")), (el, f) => { setText(el.lastChild, f[1]); toggle(el, "alert", f[0] === "Last"); });
    const t = c.target; const b = c.boss;
    this.box.children[2].hidden = !t;
    if (t) { const known = b && Number.isFinite(b.health); toggle(this.foe, "words", !known); drawBar(this.foe, { id: "health", name: `${b && b.label ? `${b.label}: ` : ""}${cap(t.name)}${b && b.phase ? ` \u00b7 phase ${b.phase}` : ""}`, value: known ? b.health : 0, max: known ? 100 : 0 }, { percent: false }); if (!known) setText(this.foe.firstChild.lastChild, [t.condition, t.distance].filter(Boolean).join(" \u00b7 ")); }
  }
};

// A thin line of the most important resources, for small screens.
const Strip = { start() { this.box = $("strip"); Bus.on("state", (p) => { if (p === "resources" || p === "all") Frame.ask("strip", () => keyed(this.box, State.me.resources.slice(0, 5), (r) => r.id, () => bar(), (el, r) => drawBar(el, { ...r, name: r.abbrev || r.name }, { percent: false }))); });
  Bus.on("state", (p) => { if (p !== "resources") return; for (const r of State.me.resources) { const low = !r.load && r.max > 0 && (100 * r.value) / r.max <= Settings.data.play.warnAt; const k = `${State.me.key}/${r.id}`; if (low && !this.low[k] && Settings.data.chat.notify.warnings) announce(`${r.name} is low.`, true); this.low[k] = low; } }); }, low: {} };

// Small screens: the text always there, panels over it one group at a time.
const Small = {
  on: false,
  GROUPS: { game: [], map: ["map"], people: ["target", "occupants", "party", "companions", "vehicle"] },
  // (the character's panels, a page at a time)
  PAGES: { status: ["Status", ["environment", "effects", "stats", "resources", "wallet"]], items: ["Items", ["equipment", "inventory"]], journal: ["Journal", ["journal", "techniques"]] },
  page: "status",
  start() {
    this.nav = $("nav"); this.view = "game"; this.query = matchMedia("(max-width: 820px)");
    const change = () => { this.on = this.query.matches; toggle($("app"), "small", this.on); if (Hotbar.box) Hotbar.draw(); this.show("game"); if (!this.on) Panels.arrange(); Input.size(); Panels.all(); Atlas.paint(); };
    if (this.query.addEventListener) this.query.addEventListener("change", change); else this.query.addListener(change);
    for (const b of this.nav.querySelectorAll("button")) b.addEventListener("click", () => this.show(b.dataset.view === this.view ? "game" : b.dataset.view));
    Bus.on("show", (v) => { if (this.on) this.show(v); });
    Bus.on("settings", () => { if (this.on) this.place(); this.pad(); });
    Bus.on("state", (p) => { if (p === "room" || p === "all") this.pad(); });
    // the space the on-screen keyboard leaves is the space there is
    const vv = window.visualViewport;
    // While something is being typed on a phone, only the text and the line.
    const typing = () => toggle($("app"), "typing", this.on && Keys.typing(document.activeElement) && $("cmdform").contains(document.activeElement) && (vv ? vv.height : window.innerHeight) < this.tall * 0.78);
    this.tall = window.innerHeight; document.addEventListener("focusin", () => setTimeout(typing, 60)); document.addEventListener("focusout", () => setTimeout(typing, 60));
    const fit2 = () => { this.tall = Math.max(this.tall, vv ? vv.height : window.innerHeight); typing(); document.documentElement.style.setProperty("--vh", `${vv ? vv.height : window.innerHeight}px`); if (vv && this.on) window.scrollTo(0, 0); if (Terminal.stuck) Terminal.bottom(); };
    if (vv) { vv.addEventListener("resize", fit2); vv.addEventListener("scroll", fit2); } window.addEventListener("resize", fit2); fit2();
    change(); this.pad();
  },
  show(v) {
    this.view = v; $("app").dataset.view = v;
    for (const b of this.nav.querySelectorAll("button")) setAttr(b, "aria-current", b.dataset.view === v ? "page" : null);
    if (this.on) { this.place(); Panels.all(); Atlas.paint(); if (v === "chat") { Chat.unread[Chat.tab()] = 0; Chat.redraw(); Chat.drawTabs(); } if (v === "game") Terminal.bottom(); else announce(`${cap(v)} panels`); }
  },
  // (in small mode the groups say what is together, not the desktop layout)
  place() {
    const sheet = $("sheet"); const self = this.view === "character"; const tabs = $("sheet-tabs"); tabs.hidden = !self;
    if (!tabs.firstChild) for (const [k, [t]] of Object.entries(this.PAGES)) tabs.append(h("button", { type: "button", "data-page": k, click: () => { this.page = k; this.place(); sheet.scrollTop = 0; Panels.all(); } }, t));
    for (const b of tabs.children) setAttr(b, "aria-pressed", b.dataset.page === this.page);
    const group = self ? this.PAGES[this.page][1] : this.GROUPS[this.view] || [];
    for (const id of [...group, ...PANELS.filter((x) => !group.includes(x))]) { const mine = group.includes(id); const el = Panels.boxes[id].el; const to = mine ? sheet : $("stash"); if (el.parentNode !== to || mine) to.append(el); }
  },
  pad() {
    const want = Settings.data.play.movePad; const on = want === "on" || (want === "auto" && this.on && matchMedia("(pointer: coarse)").matches);
    const p = $("movepad"); p.hidden = !on || !State.me.playing; if (p.hidden) return;
    const open = new Set(Object.keys(State.me.info.exits || {}).map((x) => DIRS[x] || x));
    // A cross of directions round Look. The corners are the slanting ways
    // where a room has them, and up and down where it has not.
    if (!p.firstChild) for (const spot of [["northwest", "up"], ["north"], ["northeast", "down"], ["west"], ["look"], ["east"], ["southwest", "up"], ["south"], ["southeast", "down"]]) p.append(h("button", { type: "button", "data-spot": spot.join(" "), click: (e) => Game.send(e.currentTarget.dataset.dir, { by: "button" }) }));
    const used = new Set();
    for (const b of p.children) {
      const spot = b.dataset.spot.split(" "); const d = spot.find((x) => open.has(x) && !used.has(x)) || spot[spot.length - 1]; const ok = d === "look" || (open.has(d) && !used.has(d));
      if (ok) used.add(d);
      b.dataset.dir = d; setText(b, { look: "Look", up: "Up", down: "Down", north: "N", south: "S", east: "E", west: "W", northeast: "NE", northwest: "NW", southeast: "SE", southwest: "SW" }[d]);
      setAttr(b, "aria-label", ok ? cap(d) : `${cap(d)}: no way there`); toggle(b, "shut", !ok); b.dataset.corner = spot.length > 1 ? "yes" : "";
    }
  }
};

const EventLog = { start() { this.box = $("events"); const say = (t) => { if (!Settings.data.layout.events) return; this.box.append(h("div", {}, h("time", {}, new Date().toLocaleTimeString()), ` ${t}`)); while (this.box.childElementCount > 200) this.box.firstElementChild.remove(); this.box.scrollTop = this.box.scrollHeight; };
  Bus.on("connection", ({ state }) => say(`Connection: ${state}`)); Bus.on("sent", ({ shown, by }) => say(`${words(by)}: ${shown}`)); Bus.on("toast", (t) => say(t.text)); Bus.on("Room.Info", (d) => say(`Arrived: ${str(obj(d).name, 80)}`)); Bus.on("Achievements.Progress", (d) => say(`Progress: ${str(obj(d).name, 80)}`)); Bus.on("Economy.Notice", (d) => say(str(obj(d).text, 200))); Bus.on("character", (m) => { clear(this.box); if (m.name) say(`Playing ${m.name}`); }); } };

// The settings. Every control saves at once.
const Prefs = {
  open(page) {
    const S = Settings.data;
    const pages = { look: "Look", text: "Text", combat: "Combat", keys: "Keys and hotbar", chat: "Communication", words: "Aliases", map: "Map colors", logs: "Logs", access: "Accessibility" };
    const body = h("div", { class: "pref-body" }); const tabs = h("div", { class: "pref-tabs", role: "group", "aria-label": "Settings pages" });
    const show = (p) => { for (const b of tabs.children) setAttr(b, "aria-pressed", b.dataset.p === p); clear(body); add(body, [this[p](S, () => show(p))]); };
    add(tabs, Object.entries(pages).map(([k, t]) => h("button", { type: "button", "data-p": k, click: () => show(k) }, t)));
    Dialog.open("Settings", [tabs, body, h("footer", { class: "row" }, h("span", { class: "k" }, `Kept in this browser${State.me.name ? ` for ${State.me.name}` : ""}.`), h("button", { type: "button", click: () => { menu("Reset every setting?", [["Yes, reset them all", () => { Settings.reset(); show("look"); }], ["No", () => {}]], h("p", {}, "Theme, layout, hotbars, keys, aliases and the look of the map go back to how they came. Markers and notes on the map are kept by the game and stay. Logs are not touched.")); } }, "Reset to default"))], { class: "wide" });
    show(page || "look");
  },
  pick(label, value, options, set) { const s = h("select", { change: (e) => set(e.target.value) }, options.map(([v, t]) => h("option", { value: v }, t))); s.value = value; return h("label", {}, label, s); },
  range(label, value, lo, hi, step, set, unit = "") { const o = h("output", {}, `${value}${unit}`); return h("label", {}, label, h("span", { class: "row tight" }, h("input", { type: "range", min: lo, max: hi, step, value, "aria-label": label, input: (e) => { setText(o, `${e.target.value}${unit}`); set(Number(e.target.value)); } }), o)); },
  check(label, value, set) { return h("label", { class: "check" }, h("input", { type: "checkbox", checked: value, change: (e) => set(e.target.checked) }), label); },
  colors(title, names, now, store, save) { return h("fieldset", {}, h("legend", {}, title), h("div", { class: "swatches" }, names.map(([k, t]) => h("label", {}, h("input", { type: "color", value: color(now[k]) || "#888888", input: (e) => { store[k] = e.target.value; save(); } }), t))), h("button", { type: "button", click: () => { for (const [k] of names) delete store[k]; save(); } }, "As the theme has them")); },

  look(S, again) {
    const save = () => Settings.save("look"); const t = Settings.theme();
    const fonts = [["", "As the theme has it"], ["clean", "Clean (Instrument Sans)"], ["angular", "Angular (Tektur)"], ["system", "My device's"], ["sans", "Sans"], ["serif", "Serif"], ["rounded", "Rounded"], ["mono", "Monospace"]];
    return [this.pick("Theme", S.look.theme || t.id, Settings.themes(), (v) => { S.look.theme = v; S.look.colors = {}; save(); again(); }), this.pick("Interface font", S.look.font, fonts, (v) => { S.look.font = v; save(); }), this.pick("Title font", S.look.title_font, fonts, (v) => { S.look.title_font = v; save(); }), this.range("Interface size", S.look.ui, 11, 24, 1, (v) => { S.look.ui = v; save(); }, "px"),
      this.pick("Background", S.look.background, [["plain", "Plain"], ["grain", "Grain"], ["glow", "Soft glow"]], (v) => { S.look.background = v; save(); }),
      this.colors("Colors", [["background", "Background"], ["panel", "Panels"], ["border", "Borders"], ["accent", "Accent"], ["text", "Text"], ["muted", "Quiet text"], ["terminal", "Terminal"], ["terminal_text", "Terminal text"]], t.colors, S.look.colors, save),
      this.colors("Resource bars", State.me.resources.length ? State.me.resources.map((r) => [r.id, r.name]) : [["health", "Health"], ["stamina", "Stamina"], ["energy", "Energy"]], Object.fromEntries((State.me.resources.length ? State.me.resources : [{ id: "health" }, { id: "stamina" }, { id: "energy" }]).map((r) => [r.id, Settings.resourceColor(r.id, r.color)])), S.look.resources, save),
      this.colors("Item rarity", RARITY.map((_, i) => [i, `Tier ${i}`]), t.rarity, S.look.rarity, save)];
  },
  text(S) {
    const save = () => Settings.save("look"); const play = () => Settings.save("play");
    return [this.pick("Game text font", S.look.text_font, [["", "As the theme has it"], ["mono", "Monospace (JetBrains Mono)"], ["clean", "Clean (Instrument Sans)"], ["system", "My device's"], ["sans", "Sans"], ["serif", "Serif"], ["rounded", "Rounded"]], (v) => { S.look.text_font = v; save(); }), h("p", { class: "k" }, "Maps and tables in the text line up only in a monospace font."),
      this.range("Text size", S.look.size, 10, 32, 1, (v) => { S.look.size = v; save(); }, "px"), this.range("Line spacing", S.look.leading, 1, 2.4, 0.05, (v) => { S.look.leading = v; save(); }), this.range("Letter spacing", S.look.letter, 0, 3, 0.25, (v) => { S.look.letter = v; save(); }, "px"),
      this.range("Lines kept", S.play.scrollback, 200, 20000, 100, (v) => { S.play.scrollback = v; play(); }), this.check("Show what I send", S.play.echo, (v) => { S.play.echo = v; play(); }), this.check("Show the game's prompt under the text", S.play.prompt, (v) => { S.play.prompt = v; play(); }), this.check("Show what is said in the terminal too", S.play.chatInTerminal, (v) => { S.play.chatInTerminal = v; play(); })];
  },
  combat(S) {
    const detail = State.me.controls.detail || [];
    return [detail.length ? this.pick("How fights are told", S.play.combatText, [["", "As I set it in the game"], ...detail.map((d) => [d, cap(d)])], (v) => { S.play.combatText = v; Settings.save("play"); if (v) Game.send(`combat ${v}`, { by: "button" }); }) : null,
      this.check("Marks beside combat lines", S.play.combatMarks, (v) => { S.play.combatMarks = v; Settings.save("play"); }), this.check("Percentages on bars", S.play.percent, (v) => { S.play.percent = v; Settings.save("play"); }), this.range("Warn when a resource is under", S.play.warnAt, 0, 60, 5, (v) => { S.play.warnAt = v; Settings.save("play"); }, "%"),
      this.colors("Marks", Object.entries(COMBAT_KINDS).map(([k, x]) => [k, `${x[0]} ${x[1]}`]), Settings.theme().combat, S.look.combat, () => Settings.save("look"))];
  },
  keys(S, again) {
    const save = () => Settings.save("bars");
    return [h("p", {}, "With nothing being typed, 1 to 9 press the first row of the hotbar and Shift with 1 to 9 the second. Escape goes to the command line and back."), this.check("Also while the command line is empty", S.play.keysWhenEmpty, (v) => { S.play.keysWhenEmpty = v; Settings.save("play"); }),
      this.pick("Movement keys", S.play.moveKeys, [["off", "Off"], ["arrows", "Arrow keys"], ["wasd", "W A S D"], ["numpad", "Number pad"]], (v) => { S.play.moveKeys = v; Settings.save("play"); }), this.pick("Movement buttons", S.play.movePad, [["auto", "On touch screens"], ["on", "Always"], ["off", "Never"]], (v) => { S.play.movePad = v; Settings.save("play"); }),
      h("fieldset", {}, h("legend", {}, "Function keys"), Array.from({ length: 12 }, (_, i) => `F${i + 1}`).map((k) => h("label", {}, k, h("input", { value: str(S.bars.keys[k], 200), maxlength: 200, placeholder: "a command", change: (e) => { const v = line(e.target.value).trim(); if (v) S.bars.keys[k] = v; else delete S.bars.keys[k]; save(); } })))),
      h("button", { type: "button", click: () => { document.querySelector("dialog[open]").close(); Bus.emit("show", "game"); Hotbar.setEditing(true); } }, "Change the hotbar's buttons"),
      h("button", { type: "button", click: () => { S.bars.pages = []; S.bars.page = 0; S.bars.touched = false; save(); Hotbar.fill(); again(); } }, "Fill the hotbar with my techniques again")];
  },
  chat(S) {
    const save = () => Settings.save("chat"); const n = S.chat.notify; const tabs = TABS.slice(1);
    const chans = [...new Set([...State.me.channels.map((c) => c.name), ...Object.keys(Settings.welcome.tabs)])];
    return [this.check("Times", S.chat.times, (v) => { S.chat.times = v; save(); }), h("fieldset", {}, h("legend", {}, "Tabs always in the row"), tabs.map(([k, t]) => this.check(t, S.chat.pins.includes(k), (v) => { S.chat.pins = v ? [...S.chat.pins, k] : S.chat.pins.filter((x) => x !== k); save(); }))), h("p", { class: "k" }, "The others are under More, and come into the row when something is said there."),
      h("fieldset", {}, h("legend", {}, "Where each channel goes"), chans.map((c) => this.pick(cap(c), Chat.tabOf(c), tabs.filter(([k]) => !["gameplay", "combat", "quests", "companions", "vehicles", "loot", "money", "world", "dialogue"].includes(k)), (v) => { S.chat.tabs[c] = v; save(); }))),
      h("fieldset", {}, h("legend", {}, "The game's own text"), h("p", { class: "k" }, "Each has a tab. What you choose to have only there is left out of the running text; answers to what you type are always shown."),
        Object.entries(MOVABLE).map(([k, t]) => this.pick(t, S.chat.routes[k] === "feed" ? "feed" : "both", [["both", "In the text, and in its tab"], ["feed", "Only in its tab"]], (v) => { if (v === "feed") S.chat.routes[k] = v; else delete S.chat.routes[k]; save(); }))),
      h("fieldset", {}, h("legend", {}, "Notices"), this.check("Tells", n.tells, (v) => { n.tells = v; save(); }), this.check("Party invitations", n.party, (v) => { n.party = v; save(); }), this.check("When my name is said", n.mentions, (v) => { n.mentions = v; save(); }), this.check("Warnings in fights and low resources", n.warnings, (v) => { n.warnings = v; save(); }),
        "Notification" in window ? this.check("On my desktop, when this page is in the background", n.desktop, (v) => { n.desktop = v; save(); if (v) Notification.requestPermission(); }) : null)];
  },
  words(S, again) {
    const map = S.words.aliases; const save = () => { Settings.save("words"); again(); };
    const name = h("input", { maxlength: 20, "aria-label": "New alias" }); const what = h("input", { maxlength: 400, "aria-label": "What it sends" }); const note = h("p", { class: "bad", role: "alert" });
    return [h("p", {}, "A short word that sends something longer. Separate commands with ; and use $1, $2 or $* for the words you type after it. An alias is not looked for inside another."),
      Object.keys(map).sort().map((k) => h("div", { class: "row" }, h("b", {}, k), h("span", { class: "grow" }, str(map[k], 400)), h("button", { type: "button", "aria-label": `Change ${k}`, click: () => { name.value = k; what.value = map[k]; what.focus(); } }, "Change"), h("button", { type: "button", "aria-label": `Remove ${k}`, click: () => { delete map[k]; save(); } }, "Remove"))),
      h("div", { class: "row" }, h("label", {}, "Word", name), h("label", { class: "grow" }, "Sends", what), h("button", { type: "button", class: "main", click: () => {
        const n = name.value.trim(); const v = line(what.value).slice(0, 400).trim();
        if (!Alias.valid(n)) { setText(note, "An alias is one word of up to 20 letters or digits."); return; } if (!v) { setText(note, "Say what it should send."); return; } if (Object.keys(map).length >= 100 && !(n in map)) { setText(note, "A hundred aliases are the most there can be."); return; } if (v.split(";").length > Alias.MAX) { setText(note, `An alias can have ${Alias.MAX} commands.`); return; }
        map[n] = v; save();
      } }, "Save")), note];
  },
  map(S) {
    const t = Settings.theme().colors; const c = S.map.colors;
    return [this.colors("Map", [["here", "Where you are"], ["room", "Rooms"], ["edge", "Room edges"], ["way", "Ways"], ["route", "Your route"]], { here: c.here || t.accent, room: c.room || t.raised, edge: c.edge || t.muted, way: c.way || t.border_strong, route: c.route || t.accent }, c, () => Settings.save("map")), this.check("Follow me from area to area", S.map.follow, (v) => { S.map.follow = v; Settings.save("map"); }),
      h("p", { class: "k" }, "Markers, notes, bookmarks and saved routes are kept with your character by the game. What is set here stays in this browser.")];
  },
  logs(S, again) {
    return [h("p", {}, `Logs stay in this browser, up to ${Logs.MAX} lines each, the oldest going first. Passwords and what staff commands say are never logged.`),
      Object.entries(LOGS).map(([k, t]) => h("div", { class: "row" }, h("span", { class: "grow" }, this.check(t, S.logs[k], (v) => { S.logs[k] = v; Settings.save("logs", true); })), h("span", { class: "k" }, plural(Logs.lines(k).length, "line")), h("button", { type: "button", "aria-label": `Save the ${t} log as text`, click: () => Logs.save(k) }, "Save as text"), h("button", { type: "button", "aria-label": `Clear the ${t} log`, click: () => { Logs.wipe(k); again(); } }, "Clear")))];
  },
  access(S, again) {
    const save = () => Settings.save("look"); const play = () => Settings.save("play");
    return [this.pick("Color vision", S.look.vision, [["off", "Standard colors"], ["red-green", "Red and green hard to tell apart"], ["blue-yellow", "Blue and yellow hard to tell apart"]], (v) => { S.look.vision = v; save(); }), this.pick("Movement on screen", S.look.motion, [["auto", "As my device is set"], ["reduce", "Reduced"], ["full", "Full"]], (v) => { S.look.motion = v; save(); }),
      this.pick("Screen readers read", S.play.speak, [["all", "All new text"], ["important", "All but ordinary blows in fights"], ["off", "Nothing by itself"]], (v) => { S.play.speak = v; play(); }), h("button", { type: "button", click: () => { S.look.theme = "high_contrast"; S.look.colors = {}; save(); again(); } }, "Use the high contrast theme"),
      h("button", { type: "button", click: () => { S.layout.leftOpen = S.layout.rightOpen = S.layout.chat = false; S.bars.shown = false; S.play.prompt = true; Settings.save("layout"); Settings.save("bars"); play(); } }, "Plain text only: hide every panel"),
      h("p", { class: "k" }, "Everything can be done by typing commands. Tab moves between the parts of the page; Escape goes to the command line.")];
  }
};

Bus.on("Party.Invites", (d) => { const l = arr(obj(d).invites, 5); if (l.length && Settings.data.chat.notify.party && l.length > (Prefs.invites || 0)) Toasts.show({ title: "Party invitation", text: `${str(obj(l[l.length - 1]).by, 40) || "Someone"} invites you to a party.` }); Prefs.invites = l.length; });
Bus.on("connection", ({ state }) => { if (state === "waiting" && !Net.said) { Net.said = true; Terminal.local("The connection was lost. Anything typed and not yet answered was not sent again.", "notice"); announce("The connection was lost. Reconnecting.", true); } if (state === "open") { if (Net.said) Terminal.local("Connected again.", "notice"); Net.said = false; } });

function begin() {
  Settings.load("game", "");
  Terminal.start(); Input.start(); Chat.start(); Atlas.start(); Panels.start(); Hotbar.start(); Keys.start(); Strip.start(); Fight.start(); EventLog.start(); Top.start(); SignIn.start(); Small.start();
  Bus.emit("settings"); Bus.emit("state", "all");
  // Letters of another width once the typefaces are here, and another number
  // of them on a line, which the server lays its pages out for.
  const typefaces = () => { Atlas.paint(); if (Terminal.stuck) Terminal.bottom(); Input.size(); Net.resized(); };
  if (document.fonts && document.fonts.ready) { document.fonts.ready.then(typefaces); document.fonts.addEventListener("loadingdone", typefaces); }
  setTimeout(() => document.documentElement.removeAttribute("data-starting"), 1500);
  Net.connect();
}
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", begin); else begin();
