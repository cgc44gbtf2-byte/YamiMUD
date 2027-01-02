// The atlas: the map over the whole window. The rooms of an area (local,
// area, territory) or the areas and the ways between them (region, world,
// transport); a side with what is chosen, the way there, the legend, the
// lists. Everything it shows came for this character; everything it does is
// a command line, as if typed.

const Big = {
  MODES: [["local", "Local", "Around you; follows you"], ["area", "Area", "A whole area"], ["region", "Region", "The areas of a region"], ["world", "World", "Every area you know"], ["transport", "Transport", "Ferries, trains and the like"], ["territory", "Territory", "Who holds the land"]],
  ROUTES: [["short", "Fewest rooms"], ["fast", "Fastest"], ["safe", "Safest known"], ["economical", "Least effort and tolls"]],
  mode: "area", way: "short", pay: false, zone: "", node: null, gridZoom: 1,

  open(options) {
    const o = options || {};
    if (this.box) { if (o.n) this.show(o.n); return; }
    const last = document.activeElement; const S = Settings.data.map; const tool = (sign, label, fn) => h("button", { type: "button", "aria-label": label, title: label, click: fn }, sign);
    const canvas = h("canvas", { id: "atlas-canvas", tabindex: "0", role: "application", "aria-label": "Atlas" });
    this.crumbs = h("nav", { class: "crumbs", "aria-label": "Where this is" });
    this.modes = h("div", { class: "subtabs modes", role: "group", "aria-label": "Kind of map" }, this.MODES.map(([k, t, about]) => h("button", { type: "button", "data-mode": k, title: about, click: () => this.set(k) }, t)));
    this.find = h("input", { type: "search", placeholder: "Find a place you know", "aria-label": "Find a place you know" });
    let wait = null; this.find.addEventListener("input", () => { clearTimeout(wait); wait = setTimeout(() => { if (this.find.value.trim()) Atlas.search(this.find.value); else { Atlas.results = null; this.draw(); } }, 300); });
    this.area = h("select", { "aria-label": "Area", change: () => { this.view.look(this.area.value); this.view.fits = Atlas.areas.has(this.area.value); if (!["area", "territory"].includes(this.mode)) this.set("area"); else this.lay(); } });
    this.space = h("select", { "aria-label": "Map", change: () => { this.view.space = this.space.value; this.view.pan = [0, 0]; this.view.floor = null; this.view.paint(); this.draw(); } });
    this.layer = h("select", { "aria-label": "Layer", change: () => { this.view.layer = this.layer.value; this.view.paint(); } });
    this.over = h("select", { "aria-label": "Overlay", change: () => { this.wanted = this.over.value; this.lay(); } });
    const check = (label, on, fn) => h("label", { class: "check" }, h("input", { type: "checkbox", checked: on, change: (e) => fn(e.target.checked) }), label);
    this.floor = h("span", { class: "k" }); this.floors = h("div", { class: "map-floors" }, tool("\u25b4", "Floor above", () => this.shift(1)), this.floor, tool("\u25be", "Floor below", () => this.shift(-1)));
    this.side = h("aside", { class: "atlas-side scroll", "aria-label": "About this map" });
    this.info = h("section", { "aria-live": "polite" }); this.lists = h("section"); this.legend = h("details", { class: "legend" }); if (S.legend) this.legend.open = true; this.legend.addEventListener("toggle", () => { S.legend = this.legend.open; Settings.save("map", true); });
    add(this.side, [this.info, this.lists, this.legend]);
    this.box = h("dialog", { class: "atlas", "aria-label": "Atlas" },
      h("header", {}, h("div", { class: "atlas-top" }, this.crumbs, h("div", { class: "atlas-find" }, this.find), h("button", { type: "button", class: "mini", "aria-label": "Close the atlas", click: () => this.box.close() }, "\u00d7")),
        h("div", { class: "atlas-row" }, this.modes, this.area, this.space, this.layer, this.over, check("Names", S.names, (v) => { S.names = v; this.view.labels = v; Settings.save("map", true); this.view.paint(); }))),
      h("div", { class: "atlas-body" }, h("div", { class: "map-box" }, canvas, h("div", { class: "map-tools" }, tool("+", "Zoom in", () => this.view.glide(1.35)), tool("\u2212", "Zoom out", () => this.view.glide(0.74)), tool("\u2922", "Fit the map in the window", () => this.fit()), tool("\u2316", "Center on me", () => this.set("local"))), this.floors), this.side));
    this.box.addEventListener("close", () => { this.shut(); if (last && last.isConnected) last.focus(); });
    this.box.addEventListener("keydown", (e) => { if (e.key === "/" && !Keys.typing(document.activeElement)) { e.preventDefault(); this.find.focus(); } });
    document.body.append(this.box); this.box.showModal();
    this.view = new MapView(canvas, { big: true, name: "atlas", labels: S.names, zoomed: () => this.zoomNow, keepZoom: (z) => { this.zoomNow = z; }, follow: () => this.mode === "local", scene: (g, w, hh) => this.scene(g, w, hh), picked: (x, y) => this.graph() && (this.pick(x, y), true), scaled: (f) => this.graph() && (this.gridZoom = clamp(this.gridZoom * f, 0.3, 4), true), dragged: () => { if (this.mode === "local") { this.mode = "area"; this.draw(); } }, chose: () => { Atlas.plan = null; this.draw(); }, enter: () => { if (this.graph() && this.node) this.enter(this.node); } });
    this.zoomNow = 1.2; this.wanted = ""; canvas.addEventListener("dblclick", () => { if (this.graph() && this.node) this.enter(this.node); });
    this.clock = setInterval(() => { if (this.mode === "transport") this.tick(); }, 1000);
    const from = Panels.view && Panels.view.area; this.view.centre(); if (from && from !== Atlas.area) this.view.look(from);
    Atlas.results = null; this.set(o.mode || (from && from !== Atlas.area ? "area" : "local")); if (o.n) this.show(o.n); canvas.focus();
  },
  shut() { clearInterval(this.clock); if (this.view) this.view.close(); if (this.box) this.box.remove(); this.box = this.view = null; Atlas.overlay = null; Atlas.plan = null; Atlas.paint(); },
  graph() { return ["region", "world", "transport"].includes(this.mode); },
  set(mode) {
    this.mode = mode; this.node = null; const v = this.view;
    if (this.graph()) { v.pan = [0, 0]; this.gridZoom = 1; if (mode === "transport") Net.gmcp("Yami.UI.Transport"); if (mode === "region" && !this.zone) { const z = Atlas.here_.zones || []; this.zone = z.length ? z[z.length - 1][0] : ""; } } else if (mode === "local") { this.zoomNow = clamp(this.zoomNow, 2.2, 3); v.centre(); } else { if (v.area === null) v.centre(); v.fits = true; }
    this.lay(); v.paint(); this.draw(); announce(`${(this.MODES.find((m) => m[0] === mode) || [])[1]} map`);
  },
  // Which overlay is on: territories in the territory map, else the one picked.
  lay() { const id = this.mode === "territory" ? "territory" : this.wanted; Atlas.lay(id && !this.graph() ? id : "", this.view.area); this.view.paint(); this.draw(); },
  fit() { if (this.graph()) { this.view.pan = [0, 0]; this.gridZoom = 1; this.fitted = null; this.view.paint(); } else { if (this.mode === "local") this.mode = "area"; this.view.fit(); this.draw(); } },
  shift(d) { this.view.shift(d); this.draw(); },
  show(n) { const key = Atlas.areaOf(n); if (key) { this.view.look(key, n); if (this.zoomNow < 0.7) this.zoomNow = 1.2; } Atlas.chosen = n; if (this.graph() || this.mode === "local") this.mode = "area"; this.lay(); },
  enter(key) { this.view.look(key); this.mode = "area"; this.lay(); this.view.fits = true; if (!Atlas.areas.has(key)) setTimeout(() => { if (this.view) { this.view.fits = true; this.view.paint(); } }, 350); },

  // -- the areas as a map ----------------------------------------------------------------------
  chainOf(key) { const out = []; let k = key; for (let i = 0; k && i < 20; i++) { const z = Atlas.zones.find((x) => x.key === k); if (!z) break; out.unshift(z); k = z.parent; } return out; },
  nodes() {
    let list = State.me.areas;
    if (this.mode === "region" && this.zone) list = list.filter((a) => a.key === Atlas.area && !a.zone ? false : this.chainOf(a.zone).some((z) => z.key === this.zone));
    if (this.mode === "region" && !this.zone) { const near = new Set([Atlas.area]); for (const l of Atlas.links) { if (l.from === Atlas.area) near.add(l.to); if (l.to === Atlas.area) near.add(l.from); } list = list.filter((a) => near.has(a.key)); }
    if (this.mode === "transport") { const on = new Set(Atlas.services.flatMap((s) => s.stops.filter(Boolean).map((x) => x.area))); list = list.filter((a) => on.has(a.key) || a.key === Atlas.area); }
    return list;
  },
  // Areas are placed as rooms are: by the direction of the ways between them.
  layout(list) {
    const sig = list.map((a) => a.key).join("|") + Atlas.links.length; if (this.grid && this.grid.sig === sig) return this.grid;
    const by = new Map(list.map((a) => [a.key, a])); const ways = new Map(list.map((a) => [a.key, []])); const back = { north: "south", south: "north", east: "west", west: "east", northeast: "southwest", southwest: "northeast", northwest: "southeast", southeast: "northwest", up: "down", down: "up" };
    const flat = { up: "northeast", down: "southwest" };
    for (const l of Atlas.links) { if (by.has(l.from) && by.has(l.to)) { ways.get(l.from).push([flat[l.dir] || l.dir, l.to]); ways.get(l.to).push([flat[back[l.dir]] || back[l.dir] || l.dir, l.from]); } }
    const p = new Placing((k) => by.get(k), (a) => ways.get(a.key), () => null); p.all([...by.keys()].sort(), by.has(Atlas.area) ? Atlas.area : undefined);
    this.grid = { sig, pos: p.pos, by }; this.fitted = null; return this.grid;
  },
  scene(g, w, hh) {
    if (!this.graph()) return false;
    const t = Settings.resolved.colors; const list = this.nodes(); this.spots = [];
    if (!list.length) { g.fillStyle = t.muted; g.textAlign = "center"; g.font = `14px ${FONTS.clean}`; g.fillText(this.mode === "transport" ? "You know of no public transport yet." : "You know no area here.", w / 2, hh / 2); return true; }
    const { pos } = this.layout(list); const all = [...pos.values()]; const lo = [0, 1].map((i) => Math.min(...all.map((p) => p[i]))); const hi = [0, 1].map((i) => Math.max(...all.map((p) => p[i]))); const mid = [(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2];
    if (this.fitted !== this.grid) { this.fitted = this.grid; this.base = clamp(Math.min(w / ((hi[0] - lo[0] + 1.4) * 170), hh / ((hi[1] - lo[1] + 1.4) * 96)), 0.35, 1.25); }
    const Z = this.base * this.gridZoom; const X = 170 * Z; const Y = 96 * Z; const W = 66 * Z; const H = 25 * Z; const pan = this.view.pan;
    const xy = (p) => [w / 2 + pan[0] + (p[0] - mid[0]) * X, hh / 2 + pan[1] - (p[1] - mid[1]) * Y];
    const done = new Set(); g.lineCap = "round";
    for (const l of Atlas.links) {
      const p = pos.get(l.from); const q = pos.get(l.to); const id = [l.from, l.to].sort().join("|"); if (!p || !q || done.has(id)) continue; done.add(id);
      const [x1, y1] = xy(p); const [x2, y2] = xy(q); g.strokeStyle = l.from === Atlas.area || l.to === Atlas.area ? t.muted : t.border_strong; g.lineWidth = Math.max(1, 2 * Z); g.setLineDash(l.single ? [6, 5] : []); g.beginPath(); g.moveTo(x1, y1); g.lineTo(x2, y2); g.stroke(); g.setLineDash([]);
    }
    if (this.mode === "transport") this.lines(g, pos, xy, Z, t);
    g.textAlign = "center"; g.textBaseline = "middle"; const steps = new Set(Atlas.ahead().map((s) => Atlas.areaOf(s[1])));
    for (const a of list) {
      const p = pos.get(a.key); if (!p) continue; const [x, y] = xy(p); if (x < -W || y < -H || x > w + W || y > hh + H) continue;
      const here = a.key === Atlas.area; const lay = Atlas.layers.get(a.layer); const tone = lay ? inkOf(lay.color, t.raised) : t.raised;
      g.fillStyle = mix(t.raised, tone, 0.2); g.strokeStyle = a.key === this.node ? t.focus : here || steps.has(a.key) ? t.accent : t.border_strong; g.lineWidth = a.key === this.node || here ? 2.5 : 1.2;
      g.beginPath(); if (g.roundRect) g.roundRect(x - W, y - H, W * 2, H * 2, 8 * Z); else g.rect(x - W, y - H, W * 2, H * 2); g.fill(); g.stroke();
      let name = a.name; g.font = `${Math.max(9, Math.round(13 * Z))}px ${FONTS.clean}`; while (name.length > 5 && g.measureText(name).width > W * 1.86) name = `${name.replace(/\u2026$/, "").slice(0, -1)}\u2026`;
      g.fillStyle = here ? t.accent : t.text; g.fillText(name, x, y - 7 * Z); g.fillStyle = t.muted; g.font = `${Math.max(8, Math.round(10.5 * Z))}px ${FONTS.clean}`; g.fillText(`${here ? "you are here \u00b7 " : ""}${plural(a.rooms, "room")}`, x, y + 9 * Z);
      this.spots.push([a.key, x, y, W, H]);
    }
    return true;
  },
  // The services over the map of the areas, each in its own colour.
  lines(g, pos, xy, Z, t) {
    Atlas.services.forEach((s, i) => {
      const c = inkOf(["bcyan", "byellow", "bgreen", "bmagenta", "bred", "bblue"][i % 6], t.info); const stops = s.stops.filter((x) => x && pos.has(x.area)); g.strokeStyle = c; g.lineWidth = Math.max(2, 3.5 * Z); g.setLineDash([10 * Z, 6 * Z]);
      const pairs = stops.slice(1).map((x, k) => [stops[k], x]); if (s.loop && stops.length > 2) pairs.push([stops[stops.length - 1], stops[0]]);
      for (const [a, b] of pairs) { if (a.area === b.area) continue; const [x1, y1] = xy(pos.get(a.area)); const [x2, y2] = xy(pos.get(b.area)); const bend = (26 + 14 * i) * Z; const nx = -(y2 - y1); const ny = x2 - x1; const l = Math.hypot(nx, ny) || 1; const cx = (x1 + x2) / 2 + (nx / l) * bend; const cy = (y1 + y2) / 2 + (ny / l) * bend; g.beginPath(); g.moveTo(x1, y1); g.quadraticCurveTo(cx, cy, x2, y2); g.stroke(); g.setLineDash([]); g.fillStyle = c; g.font = `${Math.max(10, Math.round(11.5 * Z))}px ${FONTS.clean}`; g.textAlign = "center"; g.fillText(s.name, (x1 + x2 + 2 * cx) / 4, (y1 + y2 + 2 * cy) / 4 - 8 * Z); g.setLineDash([10 * Z, 6 * Z]); }
      g.setLineDash([]);
    });
  },
  pick(x, y) { const hit = (this.spots || []).find(([, a, b, w, hh]) => Math.abs(x - a) <= w && Math.abs(y - b) <= hh); this.node = hit ? hit[0] : null; this.view.paint(); this.draw(); },

  // -- the side ----------------------------------------------------------------------------------
  draw() {
    if (!this.box) return;
    const v = this.view; const graph = this.graph(); const a = v.data;
    for (const b of this.modes.children) setAttr(b, "aria-pressed", b.dataset.mode === this.mode);
    const pick = (el, rows, value, hide) => { const sig = JSON.stringify(rows); if (el.sig !== sig) { el.sig = sig; clear(el); add(el, rows.map(([k, n]) => h("option", { value: k }, n))); } if (el.value !== value) el.value = value; el.hidden = hide; };
    pick(this.area, State.me.areas.map((x) => [x.key, x.name]), v.area || "", graph);
    const spaces = graph ? [] : v.spaces(); pick(this.space, spaces.map((s) => [s, (Atlas.spaces.get(s) || {}).name || (a && s === a.space ? a.name : words(s.replace(/^area:/, "")))]), v.space || (a ? a.space : ""), spaces.length < 2);
    const layers = graph ? [] : v.layers(); pick(this.layer, [["", "All layers"], ...layers.map((l) => [l, Atlas.layerName(l)])], v.layer, layers.length < 2);
    pick(this.over, [["", "No overlay"], ...Atlas.overlays.map((o) => [o.id, o.name])], this.wanted, graph || this.mode === "territory");
    const fs = graph ? [] : v.floors(); this.floors.hidden = fs.length < 2; setText(this.floor, String(v.floor === null ? "" : v.floor)); setAttr(this.floor, "title", a ? Atlas.floorName(v.space || a.space, v.floor || 0) : null);
    this.path(a, graph); this.about(a, graph); this.listing(graph); this.key(graph);
    setAttr(v.canvas, "aria-label", graph ? `${words(this.mode)} map: ${plural(this.nodes().length, "area")}. The list at the side has the same.` : `Map of ${a ? a.name : "the area"}, ${a ? Atlas.floorName(v.space || a.space, v.floor || 0) : ""}. You are in ${Atlas.here_.room || "an unknown place"}. Arrow keys move the map, plus and minus zoom, Page Up and Page Down change the floor.`);
  },
  path(a, graph) {
    const rec = State.me.areas.find((x) => x.key === this.view.area); const zones = graph ? (this.mode === "region" ? this.chainOf(this.zone) : []) : this.chainOf(rec && rec.zone);
    const parts = [["World", () => { this.zone = ""; this.set("world"); }], ...zones.map((z) => [z.name, () => { this.zone = z.key; this.set("region"); }])]; if (!graph && a) parts.push([a.name, () => this.set("area")]); if (!graph && a && this.view.floors().length > 1) parts.push([Atlas.floorName(this.view.space || a.space, this.view.floor || 0), null]);
    const sig = JSON.stringify(parts.map((p) => p[0])); if (this.crumbs.sig === sig) return; this.crumbs.sig = sig; clear(this.crumbs);
    parts.forEach(([name, fn], i) => add(this.crumbs, [i ? h("span", { "aria-hidden": "true" }, "\u203a") : null, fn ? h("button", { type: "button", class: "quiet", click: fn, "aria-current": i === parts.length - 1 ? "location" : null }, name) : h("span", {}, name)])); this.crumbs.scrollLeft = 1e5;
  },
  about(a, graph) {
    const j = Atlas.travel; const n = Atlas.chosen; const c = !graph && n ? Atlas.find(n) : null; const p = Atlas.plan && Atlas.plan.to === n ? Atlas.plan : null; const area = graph && this.node ? State.me.areas.find((x) => x.key === this.node) : null;
    const sig = JSON.stringify([j.state, j.left, j.why, j.name, n, c && [c.name, c.marks, c.shut], p, this.way, this.pay, this.node, Atlas.mark(n), Atlas.note(n), Atlas.booked(n), Atlas.at, graph]); if (this.info.sig === sig) return; this.info.sig = sig; clear(this.info);
    if (j.state !== "none") {
      add(this.info, [h("div", { class: "journey" }, h("h3", {}, j.state === "paused" ? `Paused: ${j.name}` : `Traveling to ${j.name}`), h("p", { class: "k" }, j.state === "paused" ? cap(j.why || "") : j.state === "planning" ? "Looking for the way\u2026" : `${plural(j.left, "room")} to go${j.vehicle ? ` in ${j.vehicle}` : ""}${j.seconds ? `, about ${this.time(j.seconds)}` : ""}`),
        h("div", { class: "row tight" }, j.state === "paused" ? button("Go on", () => Atlas.journey("resume")) : button("Pause", () => Atlas.journey("pause")), button("Stop", () => Atlas.journey("stop"))))]);
    }
    if (area) {
      add(this.info, [h("h3", {}, area.name), h("p", { class: "k" }, [plural(area.rooms, "known room"), Atlas.layerName(area.layer), ...this.chainOf(area.zone).map((z) => z.name).reverse()].join(" \u00b7 ")), h("div", { class: "row tight" }, button("Show its map", () => this.enter(area.key), { class: "main" }), area.key !== Atlas.area ? button("Travel there", () => Game.send(`travel ${area.name}`, { by: "button" })) : null)]); return;
    }
    if (!c) { if (j.state === "none") add(this.info, [h("p", { class: "none" }, graph ? "Choose an area to see more, or open it with a double click." : "Choose a room to see more about it.")]); return; }
    const facts = [c.terrain, c.layer !== "surface" ? Atlas.layerName(c.layer) : "", ...c.flags.map(words), c.told ? "not visited yet" : "", c.shut ? "you may not enter now" : ""].filter(Boolean); const mark = Atlas.mark(n); const note = Atlas.note(n);
    add(this.info, [h("h3", {}, c.name), h("p", { class: "k" }, facts.join(" \u00b7 ")),
      c.marks.length ? h("ul", { class: "marks" }, c.marks.map((m) => h("li", {}, h("i", { "aria-hidden": "true" }, letter(Atlas.kind(m[0]).icon)), ` ${Atlas.kind(m[0]).name}${m[1] && m[1] !== c.name ? `: ${m[1]}` : ""}`))) : null, mark ? h("p", {}, `Your marker: ${mark.name}`) : null, note ? h("p", {}, h("em", {}, note.text)) : null]);
    if (n !== Atlas.at) {
      const kind = h("select", { "aria-label": "Kind of route", change: () => { this.way = kind.value; Atlas.ask(n, { mode: this.way, pay: this.pay }); } }, this.ROUTES.map(([k, t]) => h("option", { value: k }, t))); kind.value = this.way;
      add(this.info, [h("div", { class: "row tight" }, kind, button(p ? "Look again" : "Show the way", () => Atlas.ask(n, { mode: this.way, pay: this.pay })), button("Travel", () => Atlas.go(n, { mode: this.way, pay: this.pay }), { class: "main" })),
        h("label", { class: "check" }, h("input", { type: "checkbox", checked: this.pay, change: (e) => { this.pay = e.target.checked; Atlas.ask(n, { mode: this.way, pay: this.pay }); } }), "Allow tolls and fares")]);
      if (p) add(this.info, [p.waiting ? h("p", { class: "k" }, "Looking for the way\u2026") : p.error ? h("p", { class: "warn", role: "alert" }, p.error) : h("dl", { class: "facts" }, [["Rooms", String(p.rooms)], ["Time", `about ${this.time(p.seconds)}`], ["By", p.vehicle], ["Uses", p.use], ["Tolls", p.tolls || "none known"], ["Dangers", p.dangers.length ? p.dangers.map((x) => { const r = Atlas.find(x[0]); return `${r ? r.name : "on the way"}: ${x[1]}`; }).join("; ") : "none known"]].filter((f) => f[1]).map((f) => h("div", {}, h("dt", {}, f[0]), h("dd", {}, f[1]))))]);
    }
    add(this.info, [h("div", { class: "row tight" }, button(mark ? "Remove marker" : "Mark\u2026", () => (mark ? Atlas.unmark(mark) : Panels.mark(c))), button(note ? "Change note\u2026" : "Note\u2026", () => Panels.note(c)), button(Atlas.booked(n) ? "Remove bookmark" : "Bookmark", () => Atlas.book(c)))]);
  },
  time(s) { return s < 90 ? plural(Math.max(1, Math.round(s)), "second") : `${Math.round(s / 60)} minutes`; },
  listing(graph) {
    const f = Atlas.results; const m = Atlas.mine; const a = this.view.data;
    const sig = JSON.stringify([f, graph, this.mode, this.zone, m, this.view.area, a && a.rooms.size, Atlas.zones.length, State.me.areas.length, Atlas.services.map((s) => [s.id, s.stops]), Atlas.others]); if (this.lists.sig === sig) return; this.lists.sig = sig; clear(this.lists);
    const go = (n, name, extra) => h("button", { type: "button", click: () => this.show(n) }, h("span", {}, name), extra ? h("small", {}, extra) : null); const part = (title, rows) => (rows.length ? [h("h3", {}, title), h("div", { class: "picks" }, rows)] : null);
    if (f) { add(this.lists, [h("h3", {}, `Found: ${f.q}`), f.rooms.length ? h("div", { class: "picks" }, f.rooms.map((r) => h("button", { type: "button", click: () => { if (Atlas.areaOf(r.n)) this.show(r.n); else { this.view.look(r.area); Atlas.chosen = r.n; this.mode = "area"; this.lay(); this.later = r.n; } } }, h("span", {}, r.name), h("small", {}, [r.kind && r.kind !== "note" ? Atlas.kind(r.kind).name : "", r.where].filter(Boolean).join(", "))))) : h("p", { class: "none" }, "Nothing on your map is called that.")]); return; }
    if (this.mode === "transport") { this.times = new Map(); add(this.lists, [h("h3", {}, "Services you know"), Atlas.services.length ? Atlas.services.map((s) => { const next = h("span", { class: "k" }); this.times.set(s.id, next); return h("div", { class: "service" }, h("strong", {}, s.name), h("p", {}, s.stops.map((x) => (x ? x.name : "a stop you do not know")).join(" \u2013 ")), h("p", { class: "k" }, [words(s.kind), s.fare || "free", s.duration ? `takes ${this.time(s.duration)}` : "", s.capacity ? `${s.capacity} places` : ""].filter(Boolean).join(" \u00b7 ")), next); }) : h("p", { class: "none" }, "None yet. You learn of one by finding a place where it stops.")]); this.tick(); return; }
    if (graph) {
      const tree = (parent, depth) => Atlas.zones.filter((z) => (z.parent || "") === parent).flatMap((z) => [h("button", { type: "button", class: `zone d${Math.min(depth, 5)}`, click: () => { this.zone = z.key; this.set("region"); } }, h("span", {}, z.name), h("small", {}, (Atlas.levels.find((l) => l[0] === z.level) || [0, words(z.level)])[1])), ...tree(z.key, depth + 1), ...State.me.areas.filter((x) => x.zone === z.key).map((x) => leaf(x, depth + 1))]);
      const leaf = (x, depth) => h("button", { type: "button", class: `d${Math.min(depth, 5)}`, click: () => { this.node = x.key; this.view.paint(); this.draw(); } }, h("span", {}, x.name), h("small", {}, plural(x.rooms, "room"))); const roots = [...new Set(Atlas.zones.map((z) => z.parent || "").filter((p) => !Atlas.zones.some((z) => z.key === p)))]; const loose = State.me.areas.filter((x) => !x.zone || !Atlas.zones.some((z) => z.key === x.zone));
      add(this.lists, [h("h3", {}, "The world you know"), h("div", { class: "picks tree" }, [...roots.flatMap((r) => tree(r, 0)), ...loose.map((x) => leaf(x, 0))])]); return;
    }
    add(this.lists, [part("Your party and companions", Atlas.others.map((o) => go(o.n, o.name, o.kind === "leader" ? "leads the party" : words(o.kind)))), part("Your markers", m.marks.map((x) => go(x.n, x.name, x.where))), part("Bookmarks", m.bookmarks.map((x) => go(x.n, x.name, ""))), part("Notes", m.notes.map((x) => go(x.n, x.name, x.text.slice(0, 40)))),
      part("Saved routes", m.routes.map((x) => h("button", { type: "button", click: () => Game.send(`travel ${x.name}`, { by: "button" }) }, h("span", {}, x.name), h("small", {}, "travel")))),
      a ? part("Known here", [...a.rooms.values()].filter((r) => r.marks.length).slice(0, 80).map((r) => go(r.n, r.marks[0][1] || r.name, Atlas.kind(r.marks[0][0]).name))) : null, a ? part(`Rooms of ${a.name}`, [...a.rooms.values()].sort((x, y) => x.name.localeCompare(y.name)).slice(0, 300).map((r) => go(r.n, r.name, r.n === Atlas.at ? "you are here" : ""))) : null].filter(Boolean).flat());
  },
  tick() { for (const s of Atlas.services) { const el = this.times && this.times.get(s.id); if (!el) continue; if (!s.every) { setText(el, "Leaves whenever you like."); continue; } const at = (Date.now() / 1000 - s.since); const cycle = s.wait > 0 ? s.wait - at : -at; let left = cycle; while (left < -(s.boarding || 0)) left += s.every; setText(el, left > 0 ? `Can be boarded in ${this.time(left)}.` : "Can be boarded now."); } },
  key(graph) {
    const t = Settings.resolved.colors; const o = !graph && Atlas.overlay && Atlas.overlay.area === this.view.area ? Atlas.overlay : null; const a = this.view.data; const kinds = a && !graph ? [...new Set([...a.rooms.values()].flatMap((r) => r.marks.map((m) => m[0])))] : []; const tones = a && !graph ? [...new Set([...a.rooms.values()].map((r) => r.terrain))].filter(Boolean).slice(0, 24) : [];
    const sig = JSON.stringify([graph, this.mode, o, kinds, tones, Settings.resolved.id]); if (this.legend.sig === sig) return; this.legend.sig = sig; clear(this.legend);
    const sw = (c, pattern) => { const i = h("i", { class: `sw ${["hatched", "dotted", "crossed", "outline"].includes(pattern) ? pattern : ""}`, "aria-hidden": "true" }); i.style.background = c; return i; }; const li = (sign, text) => h("li", {}, sign, text);
    add(this.legend, [h("summary", {}, "Legend"), o ? [h("h4", {}, o.name), o.note ? h("p", { class: "k" }, o.note) : null, h("ul", {}, o.legend.length ? o.legend.map((l) => li(sw(mix(t.raised, inkOf(l.color, t.info), 0.62), l.pattern), l.label)) : h("li", { class: "none" }, "Nothing known in this area."))] : null,
      graph ? h("ul", {}, li(sw(t.accent), "where you are"), li(h("b", {}, "\u2013 \u2013"), "a way in one direction only"), ...(this.mode === "transport" ? [li(h("b", {}, "\u254d"), "a service")] : []))
        : [h("ul", {}, li(sw(Settings.data.map.colors.here || t.accent), "where you are"), li(h("b", {}, "\u25b8"), "one direction only"), li(h("b", {}, "\u2508"), "a place you have not been to"), li(h("b", {}, "\u25b4\u25be"), "a way up or down"), li(h("b", {}, "\u25cb"), "another way (a portal, a ferry)"), li(sw(t.warn), "a closed door"), li(sw(inkOf("bmagenta", t.info)), "a way into another area"), li(h("b", {}, "\u2691"), "your marker"), li(h("b", {}, "\u2605"), "your bookmark"), li(h("b", {}, "\u270e"), "your note"), li(sw(inkOf("bgreen", t.good)), "your party and companions")),
          kinds.length ? [h("h4", {}, "What stands here"), h("ul", {}, kinds.map((k) => li(h("b", {}, letter(Atlas.kind(k).icon)), Atlas.kind(k).name)))] : null, !o && tones.length ? [h("h4", {}, "Terrain"), h("ul", {}, tones.map((n) => li(sw(mix(t.raised, inkOf(Atlas.tones.get(n), t.raised), 0.4)), n)))] : null]].flat().filter(Boolean).flat());
  }
};
Bus.on("map-info", () => { if (!Big.box) return; if (Big.later && Atlas.areaOf(Big.later)) { const n = Big.later; Big.later = null; Big.show(n); return; } Big.draw(); });
