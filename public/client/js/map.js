// The map of what the character knows, drawn from what the server sends
// (Yami.UI.Map, Here, Areas...). Rooms it has not been in, hidden ways and
// places it may not go are never sent, so they can't be drawn. This file
// keeps what came (Atlas) and draws the rooms of an area (MapView): once
// small in the Map panel, once large in the atlas (atlas.js).

const STEP = { north: [0, 1, 0], south: [0, -1, 0], east: [1, 0, 0], west: [-1, 0, 0], northeast: [1, 1, 0], northwest: [-1, 1, 0], southeast: [1, -1, 0], southwest: [-1, -1, 0], up: [0, 0, 1], down: [0, 0, -1] };

// Where things go that have no coordinates: a step from a neighbour that is
// placed already; on the nearest free spot when that one is taken; and to
// the side when nothing leads there. Nothing is left out. It can grow: what
// is placed stays where it is. (The server's own maps use the same rules:
// lib/yamimud/mapping/layout.rb.)
class Placing {
  // of(id): the thing; ways(thing): [[direction, id]…]; fixed(thing): [x, y, z] or null
  constructor(of, ways, fixed) { this.of = of; this.ways = ways; this.fixed = fixed; this.pos = new Map(); this.taken = new Map(); this.moved = new Set(); this.right = null; }
  key(p) { return `${p[0]},${p[1]},${p[2]}`; }
  set(id, p) { this.pos.set(id, p); this.taken.set(this.key(p), id); if (this.right === null || p[0] > this.right) this.right = p[0]; }
  // (straight on, behind what took the spot, is the last choice: the way there would run through it)
  near(p, from, src) {
    for (let r = from; r <= 24; r++) {
      let best = null; const u = src ? [p[0] - src[0], p[1] - src[1]] : null;
      const look = (dx, dy) => { const q = [p[0] + dx, p[1] + dy, p[2]]; const d = Math.abs(dx) + Math.abs(dy) + (u && u[0] * dy === u[1] * dx ? 1.5 : 0); if ((!best || d < best[1]) && !this.taken.has(this.key(q))) best = [q, d]; };
      for (let i = -r; i <= r; i++) { look(r, i); look(-r, i); if (Math.abs(i) !== r) { look(i, r); look(i, -r); } }
      if (best) return best[0];
    }
    return null;
  }
  put(id, p, apart, src) {
    if (!apart && !this.taken.has(this.key(p))) return this.set(id, p);
    const q = this.near(p, apart ? 2 : 1, src);
    if (!apart) this.moved.add(id);
    return this.set(id, q || [this.right + 2, p[1], p[2]]);
  }
  spread(ids) {
    const queue = ids.filter((id) => this.pos.has(id)); const odd = []; let at = 0;
    for (;;) {
      while (at < queue.length) {
        const id = queue[at]; at += 1; const p = this.pos.get(id);
        for (const [dir, to] of this.ways(this.of(id))) {
          if (this.pos.has(to) || !this.of(to)) continue;
          const s = STEP[dir];
          if (!s) { odd.push([id, to]); continue; }
          this.put(to, [p[0] + s[0], p[1] + s[1], p[2] + s[2]], false, p); queue.push(to);
        }
      }
      let next = null; while (odd.length && (!next || this.pos.has(next[1]))) next = odd.shift();
      if (!next || this.pos.has(next[1])) return;
      this.put(next[1], this.pos.get(next[0]), true); queue.push(next[1]);
    }
  }
  // Places all of ids; those from `first` on begin the drawing.
  all(ids, first) {
    const set = ids.filter((id) => { const c = this.fixed(this.of(id)); if (c) this.put(id, c); return c; });
    this.spread(set);
    for (const id of [first, ...ids]) if (id !== undefined && this.of(id) && !this.pos.has(id)) { this.set(id, [this.right === null ? 0 : this.right + 2, 0, 0]); this.spread([id]); }
    return this;
  }
  grow(ids) {
    for (const id of ids) { const c = !this.pos.has(id) && this.fixed(this.of(id)); if (c) this.put(id, c); }
    this.spread(ids);
    for (const id of ids) {
      if (this.pos.has(id)) continue;
      const back = this.ways(this.of(id)).find(([d, to]) => STEP[d] && this.pos.has(to));
      if (back) { const p = this.pos.get(back[1]); const s = STEP[back[0]]; this.put(id, [p[0] - s[0], p[1] - s[1], p[2] - s[2]]); }
    }
    this.spread(ids);
    for (const id of ids) if (!this.pos.has(id)) { this.set(id, [this.right === null ? 0 : this.right + 2, 0, 0]); this.spread([id]); }
  }
}

const Atlas = {
  areas: new Map(), at: null, area: null, here_: {}, chosen: null, travel: { state: "none" }, seq: 0, views: new Set(),
  zones: [], links: [], levels: [], layers: new Map(), spaces: new Map(), kinds: new Map(), overlays: [], overlay: null, services: [], others: [],
  mine: { marks: [], bookmarks: [], notes: [], routes: [] }, plan: null, tones: new Map(),

  start() {
    Bus.on("character", () => this.forget());
    const on = (name, fn) => Bus.on(`Yami.UI.${name}`, (d) => { fn.call(this, obj(d)); this.paint(); });
    on("Map", this.map); on("Here", this.here); on("Areas", this.world); on("Rooms", (d) => this.put(d, arr(d.rooms, 400)));
    on("Forget", (d) => { for (const n of arr(d.rooms, 2000)) this.drop(num(n)); });
    on("Route", this.route); on("Found", this.found); on("Overlay", this.laid); on("Transport", this.transports); on("Travel", this.moving);
    on("Places", (d) => { const l = (k) => arr(d[k], 200).map((x) => { const o = obj(x); return { n: num(o.n), name: str(o.m, 80), text: str(o.t, 300), kind: str(o.k, 40), where: str(o.in, 80), area: str(o.a, 60), mode: str(o.mode, 20), to: arr(o.to, 10).map((v) => num(v)) }; }); this.mine = { marks: l("marks"), bookmarks: l("bookmarks"), notes: l("notes"), routes: l("routes") }; });
    on("Others", (d) => { this.others = arr(d.others, 60).map((x) => { const o = obj(x); return { n: num(o.n), name: str(o.m, 60), area: str(o.a, 60), kind: str(o.k, 20), to: num(o.to) }; }); });
    Bus.on("settings", (s) => { if (!s || s === "map" || s === "look") this.paint(); });
    Bus.on("connection", ({ state }) => { if (state !== "open") this.moving({ state: "none" }); });
  },
  forget() {
    this.areas.clear(); this.at = this.area = this.chosen = this.plan = this.overlay = null; this.here_ = {}; this.travel = { state: "none" }; this.zones = []; this.links = []; this.services = []; this.others = [];
    this.mine = { marks: [], bookmarks: [], notes: [], routes: [] }; for (const v of this.views) v.reset(); this.paint();
  },
  paint() { for (const v of this.views) v.paint(); Frame.ask("map-info", () => Bus.emit("map-info")); },

  // -- what came -----------------------------------------------------------------------------
  room(x, head) {
    const o = obj(x);
    const c = Array.isArray(o.c) && o.c.length >= 2 ? [num(o.c[0]), num(o.c[1]), num(o.c[2])] : null;
    return { n: num(o.n), name: str(o.m, 80), c, terrain: str(o.t, 40), symbol: str(o.s, 2), exits: Object.entries(obj(o.e)).slice(0, 40).map(([k, v]) => [str(k, 40), num(v)]), doors: arr(o.d, 20).map(T(40)), flags: arr(o.f, 10).map(T(20)),
      marks: arr(o.k, 6).filter(Array.isArray).map((m) => [str(m[0], 40), str(m[1], 80)]), shut: !!o.x, told: !!o.u, single: arr(o.w, 20).map(T(40)), away: Object.fromEntries(Object.entries(obj(o.a)).slice(0, 40).map(([k, v]) => [k, str(v, 60)])),
      layer: str(o.l, 40) || head.layer, space: str(o.p, 60) || head.space };
  },
  put(d, list, whole) {
    const key = str(d.area, 60); if (!key) return null;
    let a = this.areas.get(key); const head = { space: str(d.space, 60), layer: str(d.layer, 40) };
    if (!a || whole) { a = { key, name: str(d.name, 80), rooms: new Map(), sheets: new Map(), pages: num(d.pages, 1), page: num(d.page, 1), total: num(d.total) }; this.areas.set(key, a); }
    Object.assign(a, head);
    const known = State.me.areas.find((x) => x.key === key);
    for (const [k, v] of Object.entries(obj(d.tones)).slice(0, 80)) this.tones.set(k, str(v, 20));
    const fresh = new Map();
    for (const x of list) {
      const r = this.room(x, head); if (!r.n) continue;
      const old = a.rooms.get(r.n); a.rooms.set(r.n, r);
      if (old && old.space !== r.space) a.sheets.clear();
      if (!old || old.exits.length !== r.exits.length || old.exits.some(([k, v], i) => r.exits[i][0] !== k || r.exits[i][1] !== v)) { if (!fresh.has(r.space)) fresh.set(r.space, []); fresh.get(r.space).push(r.n); }
    }
    if (known && a.rooms.size > known.rooms) known.rooms = a.rooms.size;
    for (const [s, ids] of fresh) { const sheet = a.sheets.get(s); if (sheet) sheet.grow(ids); }
    // (the areas looked at longest ago are asked for again when needed)
    if (this.areas.size > 12) for (const k of this.areas.keys()) if (k !== this.area && k !== key && ![...this.views].some((v) => v.area === k)) { this.areas.delete(k); break; }
    return a;
  },
  map(d) {
    const whole = num(d.part, 1) <= 1 && num(d.page, 1) <= 1; const a = this.put(d, arr(d.rooms, 400), whole); if (!a) return;
    a.page = num(d.page, 1); a.pages = num(d.pages, 1);
    // (a very large area comes in pages: the next once this one is here)
    if (num(d.part, 1) >= num(d.parts, 1) && a.page < a.pages && [...this.views].some((v) => v.area === a.key && v.big)) Net.gmcp("Yami.UI.Map", { area: a.key, page: a.page + 1 });
  },
  drop(n) { for (const a of this.areas.values()) if (a.rooms.delete(n)) { a.sheets.clear(); for (const r of a.rooms.values()) for (const e of r.exits) if (e[1] === n) e[1] = 0; } if (this.chosen === n) this.chosen = null; },
  here(d) {
    const key = str(d.area, 60); const was = this.area;
    this.at = num(d.num); this.area = key; this.known = arr(d.rooms).length > 0;
    this.here_ = { room: str(d.room, 80), area: str(d.name, 80), space: str(d.at_space || d.space, 60), layer: str(d.at_layer || d.layer, 40), floor: str(d.floor, 40), zones: arr(d.zones, 12).filter(Array.isArray).map((z) => z.map(T(80))) };
    if (this.known) this.put(d, arr(d.rooms, 60));
    if (this.known && !State.me.areas.some((a) => a.key === key)) State.me.areas.push({ key, name: str(d.name, 80), rooms: 1, space: str(d.space, 60), layer: str(d.layer, 40) });
    if (this.plan && this.plan.to === this.at) this.plan = null;
    for (const v of this.views) v.moved(was !== key);
  },
  world(d) {
    State.me.areas = arr(d.areas, 500).map((a) => row(a, { key: T(60), name: T(80), rooms: num, space: T(60), layer: T(40), zone: T(60) }));
    this.zones = arr(d.zones, 500).map((z) => row(z, { key: T(60), level: T(40), name: T(80), parent: T(60), areas: num }));
    this.links = arr(d.links, 600).filter(Array.isArray).map((l) => ({ from: str(l[0], 60), dir: str(l[1], 40), to: str(l[2], 60), a: num(l[3]), b: num(l[4]), single: !!l[5] }));
    this.levels = arr(d.levels, 30).filter(Array.isArray).map((l) => [str(l[0], 40), str(l[1], 60)]);
    this.layers = new Map(arr(d.layers, 60).filter(Array.isArray).map((l) => [str(l[0], 40), { name: str(l[1], 60), color: str(l[2], 20) }]));
    this.spaces = new Map(arr(d.spaces, 300).map((s) => { const o = obj(s); return [str(o.id, 60), { name: str(o.name, 80), scale: str(o.scale, 40), layer: str(o.layer, 40), inside: str(o.inside, 60), floors: Object.fromEntries(Object.entries(obj(o.floors)).slice(0, 80).map(([k, v]) => [k, str(v, 40)])) }]; }));
    this.kinds = new Map(arr(d.markers, 100).filter(Array.isArray).map((k) => [str(k[0], 40), { name: str(k[1], 60), icon: str(k[2], 2), color: str(k[3], 20) }]));
    this.overlays = arr(d.overlays, 60).filter(Array.isArray).map((o) => ({ id: str(o[0], 40), name: str(o[1], 60), live: !!o[2], about: str(o[3], 200) }));
  },

  // The drawing of one map space of an area: {pos: Map(number => [x, y, z])}.
  sheet(a, space) {
    let s = a.sheets.get(space);
    if (!s) {
      s = new Placing((n) => { const r = a.rooms.get(n); return r && r.space === space ? r : null; }, (r) => r.exits.filter((e) => e[1]), (r) => r.c);
      s.all([...a.rooms.values()].filter((r) => r.space === space).map((r) => r.n).sort((x, y) => x - y));
      a.sheets.set(space, s);
    }
    return s;
  },
  find(n) { for (const a of this.areas.values()) if (a.rooms.has(n)) return a.rooms.get(n); return null; },
  areaOf(n) { for (const a of this.areas.values()) if (a.rooms.has(n)) return a.key; return null; },
  floorName(space, z) { const s = this.spaces.get(space); const own = s && s.floors[String(z)]; return own || (z === 0 ? "Ground floor" : `Floor ${z > 0 ? "+" : ""}${z}`); },
  layerName(id) { const l = this.layers.get(id); return l ? l.name : words(id || "surface"); },
  kind(id) { return this.kinds.get(id) || { name: words(id), icon: "\u2022", color: "white" }; },
  mark(n) { return this.mine.marks.find((m) => m.n === n); },
  note(n) { return this.mine.notes.find((m) => m.n === n); },
  booked(n) { return this.mine.bookmarks.some((m) => m.n === n); },
  need(key) { if (key && !this.areas.has(key)) Net.gmcp("Yami.UI.Map", { area: key }); },

  // -- going somewhere ---------------------------------------------------------------------------
  // The server finds the way over places this character knows, and walks it
  // with ordinary moves (the travel command); a fight, a closed way or a move
  // by hand stops it there. Here it is only asked for and shown.
  ask(n, options) { this.seq += 1; this.wanted = this.seq; this.plan = { to: n, waiting: true }; Net.gmcp("Yami.UI.Route", { to: n, id: this.seq, ...(options || {}) }); this.paint(); },
  route(d) {
    if (d.id !== undefined && num(d.id) !== this.wanted) return;
    if (d.error) { this.plan = { to: num(d.to), error: str(d.error, 300) }; Bus.emit("map-plan"); return; }
    this.plan = { to: num(d.to), name: str(d.name, 80), steps: arr(d.steps, 2000).filter((s) => Array.isArray(s) && s[0]).map((s) => [str(s[0], 40), num(s[1])]), mode: str(d.mode, 20), rooms: num(d.rooms), seconds: num(d.seconds), tolls: str(d.tolls, 200), vehicle: str(d.vehicle, 80),
      use: Object.entries(obj(d.use)).slice(0, 8).map(([k, v]) => `${short(v)} ${str(k, 40).toLowerCase()}`).join(", "), dangers: arr(d.dangers, 12).filter(Array.isArray).map((x) => [num(x[0]), str(x[1], 160)]) };
    Bus.emit("map-plan");
  },
  go(n, options) {
    const r = this.find(n); const name = r ? r.name : (this.mine.marks.find((m) => m.n === n) || {}).name || "a place on the map"; const o = options || {};
    Game.send(`travel #${n}${o.mode && o.mode !== "short" ? ` ${o.mode}` : ""}${o.pay ? " pay" : ""}`, { by: "button", label: `travel ${name}` });
  },
  journey(what) { Game.send(`travel ${what}`, { by: "button" }); },
  moving(d) {
    const was = this.travel; const s = str(d.state, 20) || "none";
    const same = was.state !== "none" && num(d.to) === was.to; const steps = Array.isArray(d.steps) ? arr(d.steps, 2000).filter((x) => Array.isArray(x)).map((x) => [str(x[0], 40), num(x[1])]) : null;
    this.travel = { state: s, to: num(d.to), name: str(d.name, 80), left: num(d.left), total: num(d.total), why: str(d.why, 160), vehicle: str(d.vehicle, 80), seconds: num(d.seconds), steps: steps || (same && ["walking", "driving"].includes(s) ? was.steps.slice(Math.max(0, was.left - num(d.left))) : []) };
    if (was.state !== s && ["walking", "driving"].includes(s) && was.state !== "planning") announce(`Traveling to ${this.travel.name}: ${plural(this.travel.left, "room")}.`);
    if (s === "paused" && was.state !== "paused") announce(`Travel paused: ${this.travel.why}.`, true);
    this.paint();
  },
  active() { return ["planning", "walking", "driving"].includes(this.travel.state); },
  // The rooms still ahead: of the journey, else of the route looked at.
  ahead() { return this.active() ? this.travel.steps : this.plan && this.plan.steps ? this.plan.steps : []; },

  // Marks, notes and bookmarks are the character's, kept by the server.
  setMark(r, name, kind) { Game.send(`map mark ${line(name)}${kind ? ` ${kind}` : ""} at #${r.n}`, { by: "button", label: `map mark ${line(name)}` }); },
  unmark(m) { Game.send(`map unmark ${m.name}`, { by: "button" }); },
  setNote(r, text) { Game.send(`map note #${r.n} ${line(text).trim() || "clear"}`, { by: "button", label: `map note ${r.name}` }); },
  book(r) { Game.send(`map ${this.booked(r.n) ? "unbookmark" : "bookmark"} #${r.n}`, { by: "button", label: `map ${this.booked(r.n) ? "unbookmark" : "bookmark"} ${r.name}` }); },

  search(q) { Net.gmcp("Yami.UI.Find", { q: str(q, 60) }); },
  found(d) { this.results = { q: str(d.q, 60), rooms: arr(d.rooms, 40).map((r) => ({ n: num(obj(r).n), name: str(obj(r).m, 80), area: str(obj(r).area, 60), where: str(obj(r).in, 80), kind: str(obj(r).k, 40) })) }; Bus.emit("map-found"); },
  lay(id, area) { if (!id) { this.overlay = null; this.paint(); return; } this.overlayAsked = `${id} ${area}`; Net.gmcp("Yami.UI.Overlay", { overlay: id, area }); },
  laid(d) {
    const o = { id: str(d.overlay, 40), name: str(d.name, 60), area: str(d.area, 60), note: str(d.note, 200), legend: arr(d.legend, 60).map((l) => ({ label: str(obj(l).l, 120), color: str(obj(l).c, 20), pattern: str(obj(l).p, 20) })), rooms: new Map(Object.entries(obj(d.rooms)).slice(0, 4000).map(([k, v]) => [num(k), num(v)])) };
    if (this.overlayAsked === `${o.id} ${o.area}`) this.overlay = o;
  },
  transports(d) {
    const t = Date.now() / 1000;
    this.services = arr(d.services, 100).map((x) => { const o = obj(x); return { ...row(o, { id: T(40), name: T(80), kind: T(30), exit: T(40), every: num, boarding: num, wait: num, duration: num, capacity: num, fare: T(60), movement: T(40), about: T(300) }), loop: !!o.loop, since: t, stops: arr(o.stops, 32).map((s) => (s ? { n: num(obj(s).n), name: str(obj(s).m, 80), area: str(obj(s).a, 60) } : null)) }; });
  }
};

// The colour a name like "bgreen" has in this theme.
const inkOf = (name, d) => { const i = Settings.resolved && Settings.resolved.inks; return color((i && i[name === "dim" ? "bblack" : name]) || "") || color(name) || d; };
const mix = (a, b, f) => { const p = (c) => [1, 3, 5].map((i) => parseInt(c.slice(i, i + 2), 16)); const x = p(a); const y = p(b); return `#${x.map((v, i) => Math.round(v * (1 - f) + y[i] * f).toString(16).padStart(2, "0")).join("")}`; };

// One drawing of the rooms of an area on a canvas: which area, map space and
// floor, how near, how far moved aside. `big` is the atlas's, which also
// shows names, overlays and everything that stands somewhere.
class MapView {
  constructor(canvas, options) {
    Object.assign(this, { canvas, big: false, name: "map", labels: false, follow: () => Settings.data.map.follow, zoomed: () => num(Settings.data.map.zoom, 1), keepZoom: (z) => { Settings.data.map.zoom = z; clearTimeout(this.zt); this.zt = setTimeout(() => Settings.save("map", true), 600); } }, options || {});
    this.reset(); Atlas.views.add(this); this.input();
    if (window.ResizeObserver) { this.watcher = new ResizeObserver(() => this.paint()); this.watcher.observe(canvas); }
  }
  close() { Atlas.views.delete(this); if (this.watcher) this.watcher.disconnect(); cancelAnimationFrame(this.gliding); }
  reset() { this.area = null; this.space = null; this.floor = null; this.pan = [0, 0]; this.layer = ""; }
  moved(other) { if (other ? this.follow() || this.area === null : this.follow() && this.area === Atlas.area) this.centre(); else if (this.area === null) this.centre(); }
  get data() { return Atlas.areas.get(this.area); }
  get sheet() { const a = this.data; return a ? Atlas.sheet(a, this.space || a.space) : null; }
  centre() { this.area = Atlas.area; this.space = Atlas.here_.space || null; this.pan = [0, 0]; const p = this.place(Atlas.at); this.floor = p ? p[2] : null; this.paint(); }
  place(n) { const s = this.sheet; return s && s.pos.get(n); }
  look(key, n) {
    this.area = key; Atlas.need(key); const a = this.data; const r = n && a && a.rooms.get(n); this.space = r ? r.space : key === Atlas.area ? Atlas.here_.space : null;
    this.pan = [0, 0]; const p = this.place(n || (key === Atlas.area ? Atlas.at : 0)); this.floor = p ? p[2] : null; if (p) this.point(p); this.paint();
  }
  // Moves so that a place on the map is in the middle.
  point(p) { const m = this.middle(); const S = this.size(); this.pan = [(m[0] - p[0]) * S, (p[1] - m[1]) * S]; }
  floors() { const s = this.sheet; return s ? [...new Set([...s.pos.values()].map((p) => p[2]))].sort((x, y) => x - y) : []; }
  spaces() { const a = this.data; return a ? [...new Set([...a.rooms.values()].map((r) => r.space))] : []; }
  layers() { const a = this.data; return a ? [...new Set([...a.rooms.values()].map((r) => r.layer))] : []; }
  shift(d) { const f = this.floors(); if (f.length) { this.floor = f[clamp(f.indexOf(this.floor) + d, 0, f.length - 1)]; this.paint(); } }
  size() { return 30 * this.zoomed(); }
  zoom(f, x, y) {
    if (this.scaled && this.scaled(f)) { this.paint(); return; }
    const was = this.size(); this.keepZoom(clamp(this.zoomed() * f, 0.08, 4)); const k = this.size() / was;
    // (the point under the finger or the pointer stays where it is)
    const cx = (x === undefined ? this.canvas.clientWidth / 2 : x) - this.canvas.clientWidth / 2; const cy = (y === undefined ? this.canvas.clientHeight / 2 : y) - this.canvas.clientHeight / 2;
    this.pan = [cx - (cx - this.pan[0]) * k, cy - (cy - this.pan[1]) * k]; this.paint();
  }
  glide(f) {
    if (document.documentElement.dataset.motion === "reduce") { this.zoom(f); return; }
    cancelAnimationFrame(this.gliding); let left = 8; const part = f ** (1 / left);
    const go = () => { this.zoom(part); left -= 1; if (left > 0) this.gliding = requestAnimationFrame(go); }; go();
  }
  fit() {
    const s = this.sheet; if (!s) return; const all = [...s.pos.values()].filter((p) => p[2] === this.floor); if (!all.length) return;
    const xs = all.map((p) => p[0]); const ys = all.map((p) => p[1]); const lo = [Math.min(...xs), Math.min(...ys)]; const hi = [Math.max(...xs), Math.max(...ys)];
    this.keepZoom(clamp(Math.min(this.canvas.clientWidth / (hi[0] - lo[0] + 2), this.canvas.clientHeight / (hi[1] - lo[1] + 2)) / 30, 0.08, 3.4)); this.point([(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2]); this.paint();
  }
  middle() {
    const s = this.sheet; if (!s) return [0, 0];
    const p = this.area === Atlas.area && s.pos.get(Atlas.at); if (p) return p;
    const all = [...s.pos.values()].filter((q) => q[2] === this.floor); if (!all.length) return [0, 0];
    return [0, 1].map((i) => (all.reduce((m, q) => Math.min(m, q[i]), Infinity) + all.reduce((m, q) => Math.max(m, q[i]), -Infinity)) / 2);
  }

  input() {
    const canvas = this.canvas; let from = null; let moved = false; const touches = new Map(); let gap = 0;
    canvas.addEventListener("pointerdown", (e) => { canvas.setPointerCapture(e.pointerId); touches.set(e.pointerId, [e.offsetX, e.offsetY]); from = [e.offsetX, e.offsetY, ...this.pan]; if (touches.size === 1) moved = false; });
    canvas.addEventListener("pointermove", (e) => {
      if (!touches.has(e.pointerId)) return;
      touches.set(e.pointerId, [e.offsetX, e.offsetY]);
      if (touches.size === 2) { const [p, q] = [...touches.values()]; const g = Math.hypot(p[0] - q[0], p[1] - q[1]); if (gap) this.zoom(g / gap, (p[0] + q[0]) / 2, (p[1] + q[1]) / 2); gap = g; moved = true; return; }
      const dx = e.offsetX - from[0]; const dy = e.offsetY - from[1];
      if (Math.abs(dx) + Math.abs(dy) > 6) moved = true;
      if (moved) { this.pan = [from[2] + dx, from[3] + dy]; this.paint(); if (this.dragged) this.dragged(); }
    });
    const up = (e) => { touches.delete(e.pointerId); gap = 0; if (touches.size === 1) { const [p] = [...touches.values()]; from = [...p, ...this.pan]; } if (e.type === "pointerup" && !moved && from) this.tap(e.offsetX, e.offsetY); };
    canvas.addEventListener("pointerup", up); canvas.addEventListener("pointercancel", up);
    canvas.addEventListener("wheel", (e) => { e.preventDefault(); this.zoom(e.deltaY < 0 ? 1.15 : 0.87, e.offsetX, e.offsetY); }, { passive: false });
    canvas.addEventListener("dblclick", (e) => this.zoom(1.6, e.offsetX, e.offsetY));
    canvas.addEventListener("keydown", (e) => {
      const d = { ArrowLeft: [40, 0], ArrowRight: [-40, 0], ArrowUp: [0, 40], ArrowDown: [0, -40] }[e.key];
      if (d) { this.pan = [this.pan[0] + d[0], this.pan[1] + d[1]]; this.paint(); if (this.dragged) this.dragged(); } else if (e.key === "+" || e.key === "=") this.glide(1.25); else if (e.key === "-") this.glide(0.8); else if (e.key === "Home") this.centre(); else if (e.key === "PageUp") this.shift(1); else if (e.key === "PageDown") this.shift(-1); else if (e.key === "Enter" && this.enter) this.enter(); else return;
      e.preventDefault(); e.stopPropagation();
    });
  }
  tap(x, y) {
    if (this.picked && this.picked(x, y)) return;
    const S = this.size(); let best = null;
    for (const [r, a, b] of this.shown || []) { const d = Math.hypot(a - x, b - y); if (d < Math.max(14, S * 0.5) && (!best || d < best[1])) best = [r, d]; }
    Atlas.chosen = best ? best[0].n : null; if (this.chose) this.chose(best ? best[0] : null); Atlas.paint();
  }

  paint() { Frame.ask(this.name, () => this.draw()); }
  // Sizes the canvas for the screen and gives its pen; null while unseen.
  pen() {
    const c = this.canvas; if (!c || !c.clientWidth || !c.isConnected) return null;
    const ratio = window.devicePixelRatio || 1; const w = c.clientWidth; const hh = c.clientHeight;
    if (c.width !== Math.round(w * ratio) || c.height !== Math.round(hh * ratio)) { c.width = Math.round(w * ratio); c.height = Math.round(hh * ratio); }
    const g = c.getContext("2d"); g.setTransform(ratio, 0, 0, ratio, 0, 0); g.clearRect(0, 0, w, hh); return [g, w, hh];
  }
  draw() {
    const pen = this.pen(); if (!pen) return;
    if (this.fits) { this.fits = false; this.fit(); }
    if (this.scene && this.scene(...pen)) return;
    const [g, w, hh] = pen; const a = this.data; if (!a) return;
    const t = Settings.resolved.colors; const mine = Settings.data.map; const s = this.sheet; const pos = s.pos; const space = this.space || a.space;
    if (this.floor === null) { const f = this.floors(); this.floor = f.includes(0) ? 0 : f[0] || 0; }
    const S = this.size(); const mid = this.middle(); const R = S * (this.big ? 0.28 : 0.33);
    const xy = (p) => [w / 2 + this.pan[0] + (p[0] - mid[0]) * S, hh / 2 + this.pan[1] - (p[1] - mid[1]) * S];
    const colour = (k, d) => color(mine.colors[k]) || d;
    const ahead = Atlas.ahead(); const route = new Set(ahead.map((x) => x[1])); const goal = ahead.length ? ahead[ahead.length - 1][1] : 0;
    const over = this.big && Atlas.overlay && Atlas.overlay.area === this.area ? Atlas.overlay : null;
    const rooms = [];
    for (const r of a.rooms.values()) { if (r.space !== space) continue; const p = pos.get(r.n); if (!p || p[2] !== this.floor) continue; const [x, y] = xy(p); if (x > -S * 2 && y > -S * 2 && x < w + S * 2 && y < hh + S * 2) rooms.push([r, x, y]); }
    this.shown = rooms;
    const way = colour("way", t.border_strong); const pathColour = colour("route", t.accent); const awayColour = inkOf("bmagenta", t.info);
    g.lineCap = "round";
    const head = (x, y, dx, dy, c) => { const l = Math.hypot(dx, dy) || 1; const ux = dx / l; const uy = dy / l; const z = Math.max(3.5, S * 0.13); g.fillStyle = c; g.beginPath(); g.moveTo(x, y); g.lineTo(x - ux * z - uy * z * 0.6, y - uy * z + ux * z * 0.6); g.lineTo(x - ux * z + uy * z * 0.6, y - uy * z - ux * z * 0.6); g.fill(); };
    for (const [r, x, y] of rooms) {
      for (const [dir, to] of r.exits) {
        const st = STEP[dir]; const q = to && pos.get(to); const next = route.has(to) && (route.has(r.n) || r.n === Atlas.at);
        const single = r.single.includes(dir);
        g.lineWidth = next ? clamp(S / 8, 2.5, 7) : clamp(S / 14, 1, 3.5);
        if (q && q[2] === this.floor) {
          const [x2, y2] = xy(q); if (!st) g.setLineDash([2, 4]);
          g.strokeStyle = next ? pathColour : way; g.beginPath(); g.moveTo(x, y); g.lineTo(x2, y2); g.stroke(); g.setLineDash([]);
          if (single && S > 12) { const l = Math.hypot(x2 - x, y2 - y) || 1; head(x2 - ((x2 - x) / l) * R * 1.25, y2 - ((y2 - y) / l) * R * 1.25, x2 - x, y2 - y, next ? pathColour : t.warn); }
        } else if (st && st[2] === 0) {
          // a way on: into another area, or to somewhere not explored
          const out = r.away[dir]; g.strokeStyle = next ? pathColour : out ? awayColour : way; g.setLineDash(out ? [] : [2, 3]); const ex = x + st[0] * S * 0.55; const ey = y - st[1] * S * 0.55;
          g.beginPath(); g.moveTo(x, y); g.lineTo(ex, ey); g.stroke(); g.setLineDash([]); if (out && S > 12) head(ex + st[0] * 3, ey - st[1] * 3, st[0], -st[1], next ? pathColour : awayColour);
        }
        if (st && r.doors.includes(dir) && st[2] === 0) { g.fillStyle = t.warn; g.fillRect(x + st[0] * S * 0.5 - 2, y - st[1] * S * 0.5 - 2, 4, 4); }
      }
    }
    g.textAlign = "center"; g.textBaseline = "middle";
    const others = new Map(); for (const o of Atlas.others) if (o.area === this.area) others.set(o.n, [...(others.get(o.n) || []), o]);
    const names = [];
    for (const [r, x, y] of rooms) {
      const here = r.n === Atlas.at; const tone = Atlas.tones.get(r.terrain); const fade = this.layer && r.layer !== this.layer;
      let fill = colour("room", tone && tone !== "dim" && tone !== "white" ? mix(t.raised, inkOf(tone, t.raised), 0.26) : t.raised); let entry = null;
      if (over) { entry = over.legend[over.rooms.get(r.n)]; fill = entry ? mix(t.raised, inkOf(entry.color, t.info), 0.62) : t.panel; }
      if (here) fill = colour("here", t.accent);
      g.globalAlpha = fade ? 0.25 : r.shut || r.told ? 0.62 : 1;
      g.fillStyle = fill; g.strokeStyle = r.n === Atlas.chosen ? t.focus : r.n === goal ? pathColour : route.has(r.n) ? pathColour : colour("edge", t.muted); g.lineWidth = r.n === Atlas.chosen ? 3 : route.has(r.n) ? 2 : 1.2;
      if (r.told) g.setLineDash([3, 2]);
      g.beginPath(); if (g.roundRect) g.roundRect(x - R, y - R, R * 2, R * 2, r.layer === "surface" ? Math.min(4, R * 0.35) : R * 0.8); else g.rect(x - R, y - R, R * 2, R * 2); g.fill(); g.stroke(); g.setLineDash([]);
      if (entry && !here && entry.pattern !== "solid" && S > 14) this.pattern(g, x, y, R, entry.pattern, t.text);
      if (r.shut && S > 14) { g.strokeStyle = t.bad; g.lineWidth = 1.5; g.beginPath(); g.moveTo(x - R * 0.7, y + R * 0.7); g.lineTo(x + R * 0.7, y - R * 0.7); g.stroke(); }
      if (S > 15) {
        const own = Atlas.mark(r.n); const m = r.marks[0]; const k = m && Atlas.kind(m[0]); const size = Math.round(S * 0.38);
        const sign = here ? "@" : own ? "\u2691" : r.n === goal ? "\u2716" : k ? k.icon : Atlas.booked(r.n) ? "\u2605" : Atlas.note(r.n) ? "\u270e" : r.symbol && r.symbol !== "." ? r.symbol : "";
        g.fillStyle = here ? t.accent_text : own ? inkOf("bmagenta", t.info) : k ? inkOf(k.color, t.text) : r.n === goal ? pathColour : own || !tone ? t.text : inkOf(tone, t.text); g.font = `${size}px ${FONTS.mono}`; g.fillText(letter(sign), x, y + 1);
      }
      if (S > 12) {
        g.fillStyle = t.muted; g.font = `${Math.round(S * 0.3)}px ${FONTS.mono}`;
        if (r.exits.some(([d]) => d === "up")) g.fillText("\u25b4", x + R * 0.95, y - R * 1.25);
        if (r.exits.some(([d]) => d === "down")) g.fillText("\u25be", x + R * 0.95, y + R * 1.4);
        if (r.exits.some(([d]) => !STEP[d])) g.fillText("\u25cb", x - R * 0.95, y - R * 1.25);
      }
      const group = others.get(r.n);
      if (group && S > 10) { g.globalAlpha = 1; g.fillStyle = inkOf(group.some((o) => o.kind === "leader") ? "byellow" : "bgreen", t.good); g.beginPath(); g.arc(x - R, y + R, Math.max(3, S * 0.13), 0, 7); g.fill(); if (group.length > 1 && S > 22) { g.fillStyle = "#000000"; g.font = `${Math.round(S * 0.22)}px ${FONTS.mono}`; g.fillText(String(group.length), x - R, y + R); } }
      if (this.big && (this.labels || r.n === Atlas.chosen || here) && !fade && S > (r.n === Atlas.chosen || here ? 8 : 62)) names.push([r, x, y, group]);
      g.globalAlpha = 1;
    }
    // names last, so that nothing covers them; one that would cover another is left out
    const boxes = []; g.font = `${clamp(Math.round(S * 0.27), 10, 14)}px ${FONTS.clean}`;
    names.sort((p, q) => (q[0].n === Atlas.at || q[0].n === Atlas.chosen ? 1 : 0) - (p[0].n === Atlas.at || p[0].n === Atlas.chosen ? 1 : 0));
    for (const [r, x, y, group] of names) {
      let text = group ? `${r.name} (${group.map((o) => o.name).join(", ")})` : r.name; const room = r.n === Atlas.chosen || r.n === Atlas.at ? 220 : S * 1.15; while (text.length > 6 && g.measureText(text).width > room) text = `${text.slice(0, -2)}\u2026`.replace(/\u2026.$/, "\u2026");
      const wide = g.measureText(text).width / 2 + 3; const b = [x - wide, y + R + 3, x + wide, y + R + 19]; if (boxes.some((o) => b[0] < o[2] && b[2] > o[0] && b[1] < o[3] && b[3] > o[1])) continue; boxes.push(b);
      g.fillStyle = t.background; g.globalAlpha = 0.72; g.fillRect(b[0], b[1], b[2] - b[0], 16); g.globalAlpha = 1; g.fillStyle = r.n === Atlas.at ? t.accent : t.text; g.fillText(text, x, y + R + 11);
    }
  }
  // A pattern as well as a colour: neither is needed to read the other.
  pattern(g, x, y, R, kind, c) {
    g.save(); g.beginPath(); g.rect(x - R, y - R, R * 2, R * 2); g.clip(); g.strokeStyle = c; g.fillStyle = c; g.globalAlpha *= 0.45; g.lineWidth = 1;
    if (kind === "hatched" || kind === "crossed") for (let i = -R * 2; i < R * 2; i += 6) { g.beginPath(); g.moveTo(x + i, y + R); g.lineTo(x + i + R * 2, y - R); g.stroke(); if (kind === "crossed") { g.beginPath(); g.moveTo(x + i, y - R); g.lineTo(x + i + R * 2, y + R); g.stroke(); } }
    else if (kind === "dotted") for (let i = -R + 3; i < R; i += 6) for (let j = -R + 3; j < R; j += 6) g.fillRect(x + i, y + j, 1.5, 1.5);
    else if (kind === "outline") { g.globalAlpha = 0.9; g.lineWidth = 3; g.strokeRect(x - R + 2, y - R + 2, R * 2 - 4, R * 2 - 4); }
    g.restore();
  }
}
