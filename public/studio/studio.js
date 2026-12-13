// YamiMUD Studio: a browser front end for the world-building API.
// No frameworks and no third-party code. Everything shown from the server is
// inserted as text (never as HTML), so builder-written names and descriptions
// cannot inject markup. Every request carries the session cookie and, for
// changes, the CSRF token.
"use strict";

const S = { csrf: null, me: null, area: null, room: null, tab: "map", terrains: {}, sel: new Set(), z: 0,
            view: { x: 0, y: 0, scale: 40 }, mapData: null, tool: "select", poll: null };

// ---------------------------------------------------------------- helpers
const $ = (id) => document.getElementById(id);
function el(tag, attrs, ...kids) {
  const e = tag.startsWith("svg:") ? document.createElementNS("http://www.w3.org/2000/svg", tag.slice(4)) : document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (k === "class") e.setAttribute("class", v);
    else if (k === "value" && "value" in e) e.value = v;
    else e.setAttribute(k, v === true ? "" : String(v));
  }
  for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) e.append(kid instanceof Node ? kid : String(kid));
  return e;
}
function clear(node) { while (node.firstChild) node.removeChild(node.firstChild); return node; }
function toast(msg, isError) {
  const t = $("toast"); t.textContent = msg; t.className = "toast" + (isError ? " error" : "");
  clearTimeout(toast.timer); toast.timer = setTimeout(() => t.classList.add("hidden"), isError ? 7000 : 2500);
}
function modal(...content) {
  const body = clear($("modal-body")); body.append(...content);
  body.append(el("div", { class: "row" }, el("button", { onclick: closeModal }, "Close")));
  $("modal").classList.remove("hidden");
}
function closeModal() { $("modal").classList.add("hidden"); }
const q = (o) => Object.entries(o).filter(([, v]) => v !== undefined && v !== null && v !== "").map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join("&");

async function api(path, body, opts = {}) {
  const init = { credentials: "same-origin", headers: {} };
  if (body !== undefined) {
    init.method = "POST"; init.body = JSON.stringify(body);
    init.headers["Content-Type"] = "application/json"; init.headers["X-CSRF-Token"] = S.csrf || "";
  }
  const res = await fetch(path, init);
  let data = {};
  try { data = await res.json(); } catch (e) { data = {}; }
  if (res.status === 401 && !opts.quiet) { showLogin(); throw new Error("not logged in"); }
  if (res.status === 409) {
    toast(`Conflict: ${data.error}. Reloaded the current version.`, true);
    const err = new Error(data.error); err.conflict = data; throw err;
  }
  if (res.status === 202) { toast(data.message || "Working in the background..."); data.accepted = true; return data; }
  if (!res.ok) { if (!opts.quiet) toast(data.error || res.statusText, true); const err = new Error(data.error || res.statusText); err.status = res.status; throw err; }
  return data;
}
const get = (path, params) => api(params ? `${path}?${q(params)}` : path);
// Failed requests already show a toast; don't let them surface as page errors.
window.addEventListener("unhandledrejection", (ev) => ev.preventDefault());

// ---------------------------------------------------------------- login
function showLogin() { $("app").classList.add("hidden"); $("login").classList.remove("hidden"); }
$("login-form").addEventListener("submit", async (ev) => {
  ev.preventDefault();
  try {
    const me = await api("/api/login", { account: $("login-account").value, password: $("login-password").value }, { quiet: true });
    $("login-password").value = ""; start(me);
  } catch (e) { $("login-error").textContent = e.message; }
});
async function boot() {
  try { start(await api("/api/session", undefined, { quiet: true })); } catch (e) { showLogin(); }
}
async function start(me) {
  S.me = me; S.csrf = me.csrf;
  $("login").classList.add("hidden"); $("app").classList.remove("hidden");
  $("who").textContent = `${me.account} (${me.role}) · YamiMUD ${me.version}`;
  S.terrains = await get("/api/terrains");
  renderTabs(); loadTree(); showTab("map");
}
$("btn-logout").addEventListener("click", async () => { await api("/api/logout", {}); location.reload(); });

// ---------------------------------------------------------------- explorer
async function loadTree() {
  const root = clear($("tree"));
  root.append(await treeLevel(""));
}
async function treeLevel(parent) {
  const data = await get("/api/tree", { parent });
  const ul = el("ul");
  for (const z of data.zones) {
    const li = el("li");
    let open = false, kids = null;
    li.append(el("span", { class: "zone", title: z.owners.join(", "), onclick: async () => {
      open = !open;
      if (open) { kids = await treeLevel(z.key); li.append(kids); } else if (kids) kids.remove();
      showZone(z.key);
    } }, `▸ ${z.name} `, el("span", { class: "muted" }, `${z.level}${z.draft ? " (draft)" : ""}`)));
    ul.append(li);
  }
  for (const a of data.areas.items) {
    ul.append(el("li", {}, el("span", { class: a.draft ? "area draft" : "area", onclick: () => openArea(a.key) },
      `▪ ${a.name} `, el("span", { class: "muted" }, `${a.key} · ${a.rooms} rooms${a.draft ? " · draft" : ""}${a.publishing ? " · publishing" : ""}`))));
  }
  if (data.areas.total > data.areas.items.length) ul.append(el("li", { class: "muted" }, `… ${data.areas.total - data.areas.items.length} more (use search)`));
  return ul;
}
let searchTimer = null;
$("search").addEventListener("input", () => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(async () => {
    const box = clear($("search-results")), text = $("search").value.trim();
    if (text.length < 2) return;
    const r = await get("/api/search", { q: text, kind: $("search-kind").value, limit: 50 });
    for (const x of r.results) {
      box.append(el("div", { onclick: () => {
        if (r.kind === "room") { openArea(x.area).then(() => selectRoom(x.id)); }
        else if (r.kind === "area") openArea(x.key);
        else { openArea(x.id.split(":")[0]).then(() => { showTab(x.kind === "npc" ? "npcs" : "objects"); editProto(x.id); }); }
      } }, `${x.name || x.key} `, el("span", { class: "muted" }, x.id || x.key)));
    }
    if (r.truncated) box.append(el("div", { class: "muted" }, "(search stopped early: narrow it down)"));
  }, 250);
});
$("btn-new-zone").addEventListener("click", () => formModal("New zone", [["level", "region"], ["key", ""], ["parent", ""], ["name", ""]],
  async (v) => { await api("/api/zone/create", v); toast("Zone created in the geography draft"); loadTree(); }));
$("btn-new-area").addEventListener("click", () => formModal("New area (starts as a draft)", [["key", ""], ["name", ""], ["zone", ""]],
  async (v) => { await api("/api/area/create", v); toast("Area draft created"); loadTree(); openArea(v.key); }));
$("btn-generate").addEventListener("click", generateDialog);

function formModal(title, fields, submit) {
  const inputs = fields.map(([name, def]) => [name, el("input", { value: def })]);
  modal(el("h2", {}, title), el("div", { class: "fields" }, inputs.flatMap(([n, i]) => [el("label", {}, n), i])),
    el("div", { class: "row" }, el("button", { class: "primary", onclick: async () => {
      const v = Object.fromEntries(inputs.map(([n, i]) => [n, i.value.trim()]));
      try { await submit(v); closeModal(); } catch (e) { /* toast shown */ }
    } }, "Create")));
}

async function showZone(key) {
  const z = await get("/api/zone", { key });
  const box = clear($("inspector"));
  box.append(el("h2", {}, `Zone ${key}`), el("p", { class: "muted" }, "Zone edits go to the geography draft (publish it from Review & publish)."),
    fieldsForm(z.fields, (field, value) => api("/api/zone/set", { key, field, value }).then(() => showZone(key))));
}

// ---------------------------------------------------------------- tabs
const TABS = [["map", "Map"], ["objects", "Objects"], ["npcs", "NPCs"], ["dialogue", "Dialogue"], ["quests", "Quests"],
  ["mechanisms", "Mechanisms"], ["environment", "Environment"], ["statistics", "Statistics"],
  ["resources", "Resources"], ["equipment", "Equipment"], ["combat", "Combat"], ["vehicles", "Vehicles & Mounts"], ["economy", "Economy"],
  ["appearance", "Appearance"], ["companions", "Companions"], ["parties", "Parties"], ["presentation", "Presentation"], ["drafts", "Drafts"]];
const VIEWS = { map: () => viewMap(), objects: () => viewObjects(), npcs: () => viewNpcs(), dialogue: () => viewDialogue(), quests: () => viewQuests(),
  mechanisms: () => viewMechanisms(), environment: () => viewEnvironment(), statistics: () => viewStatistics(), resources: () => viewResources(),
  equipment: () => viewEquipment(), combat: () => viewCombat(), vehicles: () => viewVehicles(), economy: () => viewEconomy(),
  appearance: () => viewAppearance(), companions: () => viewCompanions(), parties: () => viewParties(), presentation: () => viewPresentation(), drafts: () => viewDrafts() };
function renderTabs() {
  const nav = clear($("tabs"));
  for (const [id, label] of TABS) nav.append(el("button", { class: S.tab === id ? "active" : "", onclick: () => showTab(id) }, label));
}
function showTab(id) {
  S.tab = id; renderTabs(); clearInterval(S.poll); S.poll = null;
  VIEWS[id]();
}
async function openArea(key) {
  S.area = key; S.sel.clear(); S.room = null; S.z = 0; S.view = { x: 0, y: 0, scale: 40 };
  await refreshBadge();
  showTab(S.tab === "drafts" ? "map" : S.tab);
  const info = await get("/api/area", { area: key });
  const box = clear($("inspector"));
  box.append(el("h2", {}, `Area ${key}`), el("p", { class: "muted" },
    `${info.area.rooms} rooms · ${info.prototypes} prototypes · ${info.resets} placements · ${info.revisions} revisions` +
    (info.stale ? " · LIVE CHANGED SINCE DRAFT" : "")),
    fieldsForm(info.fields, (field, value) => api("/api/area/set", { area: key, field, value }).then(() => openArea(key))),
    el("div", { class: "row" },
      el("button", { onclick: () => formModal("Clone area into a new draft", [["key", `${key}_copy`]], (v) => api("/api/clone", { kind: "area", source: key, key: v.key }).then(() => loadTree())) }, "Clone area")));
}
async function refreshBadge() {
  const b = $("draft-badge");
  if (!S.area) { b.classList.add("hidden"); return; }
  const st = await get("/api/draft", { area: S.area });
  b.classList.remove("hidden");
  b.textContent = st.preparing ? `${S.area}: preparing draft…` : st.publishing ? `${S.area}: publishing…` :
    st.exists ? `${S.area}: draft${st.editors ? " · " + st.editors.join(", ") : ""}${st.stale ? " · live changed!" : ""}` : `${S.area}: live (edits start a draft)`;
  $("btn-undo").disabled = !(st.history && st.history.undo.length);
  $("btn-redo").disabled = !(st.history && st.history.redo.length);
  $("btn-undo").title = st.history && st.history.undo[0] ? `Undo: ${st.history.undo[0].label}` : "Nothing to undo";
  $("btn-redo").title = st.history && st.history.redo[0] ? `Redo: ${st.history.redo[0].label}` : "Nothing to redo";
  if (st.preparing || st.publishing) setTimeout(refreshBadge, 1500);
}
async function history(dir, force) {
  if (!S.area) return;
  try { const r = await api(`/api/draft/${dir}`, { area: S.area, force: !!force }); toast(`${dir}: ${r[dir]}`); }
  catch (e) { if (e.conflict && confirm(`${e.message}\n\n${dir} anyway?`)) return history(dir, true); }
  await refreshBadge(); showTab(S.tab);
  // The selected room may be gone (an undone creation): reload it quietly.
  if (S.room) selectRoom(S.room, true).catch(() => { S.room = null; clear($("inspector")); });
}
$("btn-undo").addEventListener("click", () => history("undo"));
$("btn-redo").addEventListener("click", () => history("redo"));
document.addEventListener("keydown", (ev) => {
  if (!(ev.ctrlKey || ev.metaKey) || ["INPUT", "TEXTAREA"].includes(document.activeElement.tagName)) return;
  if (ev.key === "z") { ev.preventDefault(); history("undo"); } else if (ev.key === "y") { ev.preventDefault(); history("redo"); }
});
$("btn-preview").addEventListener("click", () => { showTab("drafts"); if (S.area) reviewDraft(S.area); });

// A form of editor fields (as the server describes them); each saves on Enter or blur.
function fieldsForm(fields, save) {
  const grid = el("div", { class: "fields" });
  for (const f of fields) {
    const long = (f.value || "").length > 60 || ["description", "routine", "route", "reactions", "mind", "mechanism", "resource", "props", "nodes", "rewards", "params", "stock", "data", "env"].includes(f.name);
    const input = long ? el("textarea", { title: f.help }) : el("input", { title: f.help });
    input.value = f.value || "";
    let orig = input.value;
    const commit = async () => {
      if (input.value === orig) return;
      try { await save(f.name, input.value); orig = input.value; toast(`${f.name} saved`); refreshBadge(); }
      catch (e) { input.value = orig; }
    };
    input.addEventListener("keydown", (ev) => { if (ev.key === "Enter" && (!long || ev.ctrlKey)) { ev.preventDefault(); commit(); } });
    input.addEventListener("blur", commit);
    grid.append(el("label", { title: f.help }, f.name), input);
  }
  return grid;
}

// ---------------------------------------------------------------- map editor
const COLORS = { red: "#d05050", green: "#4caf50", yellow: "#d8c040", blue: "#4a78d0", magenta: "#b060b0", cyan: "#40b0c0", white: "#d8d8d8",
  black: "#555", bred: "#ff7070", bgreen: "#80e080", byellow: "#ffe070", bblue: "#80a8ff", bmagenta: "#e090e0", bcyan: "#80e0f0", bwhite: "#ffffff", dim: "#888" };
const DIRS = { "0,1": "north", "0,-1": "south", "1,0": "east", "-1,0": "west", "1,1": "northeast", "-1,1": "northwest", "1,-1": "southeast", "-1,-1": "southwest" };

async function viewMap() {
  const v = clear($("view"));
  if (!S.area) { v.append(el("p", { class: "muted" }, "Open an area from the explorer.")); return; }
  const tools = [["select", "Select / move"], ["room", "Add room"], ["link", "Link exit"]];
  const bar = el("div", { class: "toolbar" },
    ...tools.map(([id, label]) => el("button", { class: "tool" + (S.tool === id ? " active" : ""), onclick: () => { S.tool = id; viewMap(); } }, label)),
    el("span", { class: "muted" }, "Floor"), el("button", { onclick: () => { S.z--; drawMap(); } }, "−"), el("span", { id: "floor" }, String(S.z)),
    el("button", { onclick: () => { S.z++; drawMap(); } }, "+"),
    el("button", { onclick: deleteSelected, class: "danger" }, "Delete selected"),
    el("button", { onclick: bulkDialog }, "Bulk edit selected"),
    el("button", { onclick: () => { S.view = { x: 0, y: 0, scale: 40 }; drawMap(); } }, "Recenter"),
    el("span", { id: "map-info", class: "muted" }));
  const svg = el("svg:svg", { class: "map", id: "mapsvg" });
  v.append(bar, svg);
  installMapInput(svg);
  await drawMap(true);
}

// Only the visible window is requested (at most 3,000 rooms per request).
async function drawMap(center) {
  const svg = $("mapsvg"); if (!svg) return;
  const w = svg.clientWidth || 800, h = svg.clientHeight || 600, s = S.view.scale;
  if (center && S.mapData === null) S.view.x = 0;
  const win = { x0: Math.floor(S.view.x - w / s / 2) - 1, x1: Math.ceil(S.view.x + w / s / 2) + 1, y0: Math.floor(S.view.y - h / s / 2) - 1, y1: Math.ceil(S.view.y + h / s / 2) + 1 };
  const data = await get("/api/map", { area: S.area, z: S.z, ...win });
  if (center && data.bounds && !data.rooms.length) {
    S.view.x = (data.bounds[0] + data.bounds[2]) / 2; S.view.y = (data.bounds[1] + data.bounds[3]) / 2; return drawMap(false);
  }
  // The server leaves out empty lists and false flags.
  for (const r of data.rooms) {
    r.placed = r.placed || []; r.flags = r.flags || [];
    for (const ex of r.exits) { ex.flags = ex.flags || []; ex.requires = ex.requires || []; }
  }
  S.mapData = data;
  $("floor").textContent = String(S.z);
  $("map-info").textContent = `${data.rooms.length} rooms shown${data.truncated ? " (window limited)" : ""} · floors ${data.floors.join(", ")}${data.unplaced ? ` · ${data.unplaced} not placeable` : ""}${data.draft ? " · draft" : " · live"}`;
  clear(svg);
  const px = (x) => (x - S.view.x) * s + w / 2, py = (y) => h / 2 - (y - S.view.y) * s;
  const byId = Object.fromEntries(data.rooms.map((r) => [r.id, r]));
  const g = el("svg:g");
  for (const r of data.rooms) {
    for (const ex of r.exits) {
      const t = byId[ex.to];
      const cls = ["exit", ex.flags.includes("secret") ? "secret" : "", ex.flags.includes("hidden") ? "hidden" : "", ex.requires.length ? "cond" : "", ex.flags.includes("door") ? "door" : "", ex.other_area ? "cross" : ""].join(" ");
      if (t) g.append(el("svg:line", { class: cls, x1: px(r.x), y1: py(r.y), x2: px(t.x), y2: py(t.y) }, el("svg:title", {}, `${r.id} ${ex.dir} → ${ex.to}${ex.requires.length ? " requires " + ex.requires.join(", ") : ""}${ex.flags.length ? " [" + ex.flags.join(" ") + "]" : ""}`)));
      else if (ex.dir !== "up" && ex.dir !== "down") {
        const d = Object.entries(DIRS).find(([, n]) => n === ex.dir);
        const [dx, dy] = d ? d[0].split(",").map(Number) : [0.4, 0.4];
        g.append(el("svg:line", { class: cls, x1: px(r.x), y1: py(r.y), x2: px(r.x + dx * 0.45), y2: py(r.y + dy * 0.45) }, el("svg:title", {}, `${ex.dir} → ${ex.to}${ex.other_area ? " (another area)" : " (another floor or off-window)"}`)));
      }
    }
  }
  for (const r of data.rooms) {
    const size = Math.max(8, s * 0.6);
    const grp = el("svg:g", { class: `room${S.sel.has(r.id) ? " sel" : ""}${r.auto ? " auto" : ""}`, "data-id": r.id, transform: `translate(${px(r.x) - size / 2},${py(r.y) - size / 2})` },
      el("svg:rect", { width: size, height: size, fill: COLORS[r.color] || "#9aa" }),
      s >= 24 ? el("svg:text", { x: size / 2 - 4, y: size / 2 + 4 }, r.symbol || ".") : null,
      el("svg:title", {}, `${r.name}\n${r.id}${r.auto ? " (position from exits; drag to give it coordinates)" : ""}${r.placed.length ? "\nplaced: " + r.placed.map((p) => p.proto).join(", ") : ""}`));
    const ups = r.exits.filter((e) => e.dir === "up" || e.dir === "down").map((e) => (e.dir === "up" ? "▲" : "▼")).join("");
    if (ups && s >= 20) grp.append(el("svg:text", { class: "vert", x: size + 1, y: 9 }, ups));
    if (r.placed.length && s >= 20) grp.append(el("svg:circle", { cx: size - 3, cy: 3, r: 3, fill: "#ffd24a" }));
    g.append(grp);
  }
  svg.append(g);
}

function installMapInput(svg) {
  let drag = null;
  const toCell = (ev) => {
    const r = svg.getBoundingClientRect(), s = S.view.scale;
    const x = (ev.clientX - r.left - r.width / 2) / s + S.view.x, y = -((ev.clientY - r.top - r.height / 2) / s) + S.view.y;
    return [Math.round(x), Math.round(y)];
  };
  svg.addEventListener("wheel", (ev) => { ev.preventDefault(); S.view.scale = Math.min(80, Math.max(6, S.view.scale * (ev.deltaY < 0 ? 1.15 : 0.87))); drawMap(); }, { passive: false });
  svg.addEventListener("mousedown", (ev) => {
    const g = ev.target.closest("g.room"), id = g && g.getAttribute("data-id");
    if (S.tool === "room" && !id) {
      const [x, y] = toCell(ev);
      api("/api/room/create", { area: S.area, name: "A new room", x, y, z: S.z }).then((r) => { refreshBadge(); drawMap(); selectRoom(r.id); });
      return;
    }
    drag = { id, start: [ev.clientX, ev.clientY], view: { ...S.view }, cell: toCell(ev), moved: false };
  });
  svg.addEventListener("mousemove", (ev) => {
    if (!drag) return;
    const dx = ev.clientX - drag.start[0], dy = ev.clientY - drag.start[1];
    if (Math.abs(dx) + Math.abs(dy) > 4) drag.moved = true;
    if (!drag.id) { S.view.x = drag.view.x - dx / S.view.scale; S.view.y = drag.view.y + dy / S.view.scale; drawMapThrottled(); }
  });
  svg.addEventListener("mouseup", async (ev) => {
    if (!drag) return;
    const d = drag; drag = null;
    if (!d.id) { if (!d.moved) { S.sel.clear(); drawMap(); } return; }
    const to = toCell(ev), target = ev.target.closest("g.room"), tid = target && target.getAttribute("data-id");
    if (S.tool === "link" && tid && tid !== d.id) {
      const a = S.mapData.rooms.find((r) => r.id === d.id), b = S.mapData.rooms.find((r) => r.id === tid);
      const key = `${Math.sign(b.x - a.x)},${Math.sign(b.y - a.y)}`;
      let dir = DIRS[key];
      if (!dir || Math.abs(b.x - a.x) > 1 || Math.abs(b.y - a.y) > 1) dir = prompt("Exit name (a direction or any word):", dir || "path");
      if (dir) { await api("/api/exit/create", { room: d.id, dir, to: tid }); refreshBadge(); drawMap(); selectRoom(d.id); }
      return;
    }
    if (S.tool === "select" && d.moved && (to[0] !== d.cell[0] || to[1] !== d.cell[1])) {
      const r = S.mapData.rooms.find((x) => x.id === d.id);
      try { await api("/api/room/move", { id: d.id, x: r.x + to[0] - d.cell[0], y: r.y + to[1] - d.cell[1], z: S.z }); refreshBadge(); } catch (e) { /* toast */ }
      drawMap(); return;
    }
    if (ev.shiftKey) { S.sel.has(d.id) ? S.sel.delete(d.id) : S.sel.add(d.id); } else { S.sel.clear(); S.sel.add(d.id); }
    drawMap(); selectRoom(d.id);
  });
}
let mapTimer = null;
function drawMapThrottled() { if (mapTimer) return; mapTimer = setTimeout(() => { mapTimer = null; drawMap(); }, 60); }

async function deleteSelected() {
  if (!S.sel.size || !confirm(`Delete ${S.sel.size} room(s) from the draft?`)) return;
  for (const id of [...S.sel]) { try { await api("/api/room/delete", { id }); } catch (e) { break; } }
  S.sel.clear(); refreshBadge(); drawMap();
}
function bulkDialog() {
  if (!S.sel.size) return toast("Select rooms first (shift-click adds)", true);
  formModal(`Bulk edit ${S.sel.size} rooms`, [["field", "terrain"], ["value", ""]],
    async (v) => { const r = await api("/api/bulk", { area: S.area, ids: [...S.sel], field: v.field, value: v.value }); toast(`${r.changed} rooms changed`); refreshBadge(); drawMap(); });
}

// Room inspector: fields, exits, placements (NPCs and objects), live contents.
async function selectRoom(id, quiet) {
  S.room = id;
  const r = await api(`/api/room?${q({ id })}`, undefined, { quiet: !!quiet });
  const box = clear($("inspector"));
  const save = (field, value) => api("/api/room/set", { id, field, value, etag: r.etag }).catch((e) => { if (e.conflict) selectRoom(id); throw e; }).then(() => { selectRoom(id); drawMap(); });
  box.append(el("h2", {}, r.id), el("p", { class: "muted" }, r.draft ? "editing the draft" : "showing live (an edit starts a draft)"), fieldsForm(r.fields, save));
  box.append(el("h3", {}, "Exits"));
  for (const ex of r.exits) {
    const det = el("details", {}, el("summary", {}, `${ex.dir} → ${ex.to}`),
      fieldsForm(ex.fields, (field, value) => api("/api/exit/set", { room: id, dir: ex.dir, field, value }).then(() => { selectRoom(id); drawMap(); })),
      el("button", { class: "danger", onclick: () => api("/api/exit/delete", { room: id, dir: ex.dir }).then(() => { selectRoom(id); drawMap(); }) }, "Delete exit"));
    box.append(det);
  }
  box.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("New exit", [["dir", "north"], ["to", ""], ["back", "yes"]],
    (v) => api("/api/exit/create", { room: id, dir: v.dir, to: v.to, back: v.back !== "no" }).then(() => { selectRoom(id); drawMap(); })) }, "+ Exit (any name, any area)")));
  box.append(el("h3", {}, "Placed here (resets)"));
  for (const p of r.placed) box.append(el("div", { class: "row" }, el("span", {}, `${p.proto} ×${p.limit} (${p.type})`),
    el("button", { onclick: () => api("/api/reset/delete", { area: S.area, id: p.id }).then(() => selectRoom(id)) }, "remove")));
  box.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("Place an NPC or object", [["proto", `${S.area}:`], ["limit", "1"]],
    (v) => api("/api/reset/add", { area: S.area, room: id, proto: v.proto, limit: Number(v.limit) }).then(() => selectRoom(id))) }, "+ Place NPC/object")));
  if (r.live_contents.length) box.append(el("h3", {}, "Live contents"), el("div", {}, r.live_contents.map((c) => el("span", { class: "chip" }, `${c.name} (${c.kind})`))));
  box.append(el("div", { class: "row" },
    el("button", { onclick: () => formModal("Clone room", [["key", ""]], (v) => api("/api/clone", { kind: "room", source: id, key: v.key, area: S.area, exits: false }).then(() => drawMap())) }, "Clone")));
}

async function generateDialog() {
  const type = el("select", {}, ...["forest", "wilderness", "mountain", "ocean", "road", "city", "dungeon", "cave", "building"].map((t) => el("option", {}, t)));
  const params = el("input", { value: "width=10 height=10" }), seed = el("input", { value: "1" });
  const svg = el("svg:svg", { class: "map" });
  const parse = () => Object.fromEntries(params.value.split(/\s+/).filter((x) => x.includes("=")).map((x) => x.split("=")));
  const preview = async () => {
    const r = await api("/api/generate/preview", { type: type.value, params: parse(), seed: Number(seed.value) });
    clear(svg);
    const xs = r.rooms.map((x) => x.x), ys = r.rooms.map((x) => x.y);
    const minx = Math.min(...xs), maxy = Math.max(...ys), s = Math.max(4, Math.min(24, 560 / (Math.max(...xs) - minx + 2)));
    for (const room of r.rooms.filter((x) => x.z === 0)) svg.append(el("svg:rect", { x: (room.x - minx) * s + 10, y: (maxy - room.y) * s + 10, width: s * 0.8, height: s * 0.8, fill: COLORS[room.color] || "#9aa" }, el("svg:title", {}, room.name)));
    toast(`${r.count} rooms (seed ${r.seed}); only floor 0 drawn`);
  };
  const key = el("input", { value: "" }), zone = el("input", { value: "" });
  modal(el("h2", {}, "Procedural generation"), el("div", { class: "fields" }, el("label", {}, "type"), type, el("label", {}, "params"), params,
    el("label", {}, "seed"), seed, el("label", {}, "new area key"), key, el("label", {}, "zone"), zone),
  el("div", { class: "row" }, el("button", { onclick: preview }, "Preview"),
    el("button", { class: "primary", onclick: () => api("/api/generate/create", { type: type.value, params: parse(), seed: Number(seed.value), area: key.value, zone: zone.value }).then(() => { closeModal(); loadTree(); openArea(key.value); }) }, "Create as draft")), svg);
}

// ---------------------------------------------------------------- objects and NPC prototypes
async function protoList(kind, onPick) {
  const v = clear($("view"));
  if (!S.area) { v.append(el("p", { class: "muted" }, "Open an area first.")); return null; }
  const list = await get("/api/protos", { area: S.area, kind, limit: 500 });
  const t = el("table", {}, el("tr", {}, el("th", {}, "id"), el("th", {}, "name"), el("th", {}, "")));
  for (const p of list.items) t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); onPick(p.id); } }, p.id)), el("td", {}, p.name),
    el("td", {}, [p.mind && "mind", p.mechanism && "mechanism", p.resource && "resource"].filter(Boolean).join(" "))));
  v.append(el("div", { class: "toolbar" }, el("button", { onclick: () => formModal(`New ${kind}`, [["key", ""], ["name", ""]], (val) => api("/api/proto/create", { area: S.area, kind, ...val }).then((p) => { protoList(kind, onPick); onPick(p.id); })) }, `+ New ${kind}`),
    el("span", { class: "muted" }, `${list.total} ${kind} prototypes`)), t);
  return v;
}
function viewObjects() { protoList("item", editProto); }
async function editProto(id) {
  const p = await get("/api/proto", { id });
  const box = clear($("inspector"));
  const save = (field, value) => api("/api/proto/set", { id, field, value, etag: p.etag }).then(() => editProto(id));
  box.append(el("h2", {}, id), el("p", { class: "muted" }, `${p.kind} · placed ${p.placed}× · ${p.live} live`), fieldsForm(p.fields, save),
    el("div", { class: "row" }, el("button", { class: "danger", onclick: () => confirm(`Delete ${id}?`) && api("/api/proto/delete", { id }).then(() => showTab(S.tab)) }, "Delete"),
      el("button", { onclick: () => formModal("Clone prototype", [["key", ""]], (v) => api("/api/clone", { kind: "proto", source: id, key: v.key, area: S.area }).then(() => showTab(S.tab))) }, "Clone")));
  if (p.kind === "npc") box.append(mindDesigner(id, p.data.mind || {}, p.etag));
}

// The NPC designer: a structured editor for the "mind" field.
function mindDesigner(id, mind, etag) {
  const traits = ["sociability", "diligence", "curiosity", "courage", "greed", "caution"];
  const acts = ["sleep", "eat", "work", "travel", "trade", "socialize", "investigate", "gather", "flee", "wander"];
  const text = (k, ph) => el("input", { value: mind[k] ?? "", placeholder: ph || "", "data-k": k });
  const box = el("div", {}, el("h3", {}, "Autonomy (mind)"));
  const inputs = { personality: text("personality", "content personality id"), occupation: text("occupation"), home: text("home", "area:room"),
    work: text("work", "area:room"), market: text("market", "area:room"), work_hours: text("work_hours", "8-17"), wage: text("wage"),
    detail: text("detail", "auto | full | low"), memory: text("memory", "20") };
  const lists = { food: el("input", { value: (mind.food || []).join(" ") }), gather: el("input", { value: (mind.gather || []).join(" ") }), sells: el("input", { value: (mind.sells || []).join(" ") }) };
  const sliders = Object.fromEntries(traits.map((t) => [t, el("input", { type: "range", min: 0, max: 1, step: 0.05, value: (mind.traits || {})[t] ?? 0.5 })]));
  const checks = Object.fromEntries(acts.map((a) => [a, el("input", { type: "checkbox", checked: !mind.activities || mind.activities.includes(a) })]));
  const schedule = el("textarea", {}); schedule.value = JSON.stringify(mind.schedule || [], null, 0);
  const needs = el("textarea", {}); needs.value = JSON.stringify(mind.needs || {}, null, 0);
  box.append(el("div", { class: "fields" }, ...Object.entries(inputs).flatMap(([k, i]) => [el("label", {}, k), i]),
    ...Object.entries(lists).flatMap(([k, i]) => [el("label", {}, `${k} (ids)`), i]),
    ...traits.flatMap((t) => [el("label", {}, t), sliders[t]]),
    el("label", {}, "activities"), el("div", {}, ...acts.map((a) => el("label", { class: "chip" }, checks[a], ` ${a}`))),
    el("label", {}, "schedule"), schedule, el("label", {}, "needs"), needs));
  box.append(el("div", { class: "row" }, el("button", { class: "primary", onclick: async () => {
    const out = {};
    for (const [k, i] of Object.entries(inputs)) if (i.value.trim()) out[k] = ["wage", "memory"].includes(k) ? Number(i.value) : i.value.trim();
    for (const [k, i] of Object.entries(lists)) if (i.value.trim()) out[k] = i.value.trim().split(/\s+/);
    out.traits = Object.fromEntries(traits.map((t) => [t, Number(sliders[t].value)]));
    const on = acts.filter((a) => checks[a].checked); if (on.length !== acts.length) out.activities = on;
    try { const sc = JSON.parse(schedule.value || "[]"); if (sc.length) out.schedule = sc; const nd = JSON.parse(needs.value || "{}"); if (Object.keys(nd).length) out.needs = nd; }
    catch (e) { return toast("schedule/needs: invalid JSON", true); }
    await api("/api/proto/set", { id, field: "mind", value: JSON.stringify(out), etag }); toast("mind saved"); editProto(id);
  } }, "Save mind"), el("button", { onclick: () => api("/api/proto/set", { id, field: "mind", value: "none" }).then(() => editProto(id)) }, "Remove mind (simple NPC)")));
  return box;
}

async function viewNpcs() {
  const v = await protoList("npc", editProto);
  if (!v) return;
  v.append(el("h3", {}, "Live NPCs in this area"));
  const holder = el("div"); v.append(holder);
  const live = await get("/api/npcs", { area: S.area, limit: 200 }).catch(() => ({ items: [], total: 0 }));
  const t = el("table", {}, el("tr", {}, el("th", {}, "npc"), el("th", {}, "room"), el("th", {}, "activity")));
  for (const n of live.items) t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); inspectNpc(n.id); } }, `${n.name} (${n.id})`)), el("td", {}, n.room), el("td", {}, n.mind ? n.activity || "deciding" : "simple")));
  holder.append(el("p", { class: "muted" }, `${live.total} NPCs live (showing ${live.items.length})`), t);
}
async function inspectNpc(id) {
  const n = await get("/api/npc", { id });
  const box = clear($("inspector"));
  box.append(el("h2", {}, `${n.name}`), el("p", { class: "muted" }, `${n.id} · ${n.proto} · in ${n.room}`),
    el("div", { class: "row" }, el("button", { onclick: () => { S.statsView = "inspector"; S.statsEntity = id; showTab("statistics"); } }, "Statistics…"),
      el("button", { onclick: () => { S.resView = "inspector"; S.resEntity = id; showTab("resources"); } }, "Resources…"),
      el("button", { onclick: () => { S.gearView = "inspector"; S.gearEntity = id; showTab("equipment"); } }, "Equipment…")));
  if (!n.mind) { box.append(el("p", {}, "A simple NPC (routines only)."), el("pre", {}, JSON.stringify(n.routine_state || {}, null, 1))); return; }
  const x = n.explain;
  box.append(el("p", {}, `Doing: ${x.activity && x.activity.id ? `${x.activity.id} (${x.activity.phase})` : "deciding"} · next decision in ${x.due_in ?? "?"}s${x.low_detail ? " · low detail" : ""}`));
  box.append(el("h3", {}, "Needs"));
  for (const [k, val] of Object.entries(x.needs)) { const bar = el("div", { class: "bar" }, el("div")); bar.firstChild.style.width = `${val}%`; box.append(el("div", {}, `${k} ${val}`), bar); }
  box.append(el("h3", {}, "Options now"), el("table", {}, ...Object.entries(x.scores).map(([k, s]) => el("tr", {}, el("td", {}, k), el("td", {}, String(s))))));
  box.append(el("h3", {}, "Traits"), el("div", {}, ...Object.entries(n.traits).map(([k, s]) => el("span", { class: "chip" }, `${k} ${s}`))));
  box.append(el("h3", {}, "Memory"), el("table", {}, ...n.memory.slice(0, 30).map((m) => el("tr", {}, el("td", {}, m.k), el("td", {}, m.s || ""), el("td", {}, m.r || ""), el("td", {}, String(m.v))))));
  box.append(el("h3", {}, "Relationships"), el("table", {}, ...Object.entries(n.relations).map(([k, r]) => el("tr", {}, el("td", {}, k), el("td", {}, `affinity ${r.a}`), el("td", {}, `familiarity ${r.f}`)))));
  box.append(el("h3", {}, "Knowledge"), el("div", {}, ...Object.entries(n.knowledge).map(([k, e]) => el("span", { class: "chip", title: e.r || "" }, k))));
  box.append(el("h3", {}, "Inventory & money"), el("div", {}, ...n.inventory.map((i) => el("span", { class: "chip" }, i.name)), el("span", { class: "chip" }, JSON.stringify(n.wallet))));
  box.append(el("div", { class: "row" }, el("button", { onclick: () => api("/api/npc/think", { id }).then(() => setTimeout(() => inspectNpc(id), 600)) }, "Decide now"),
    el("button", { onclick: () => inspectNpc(id) }, "Refresh")));
  clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "npcs") inspectNpc(id); }, 4000);
}

// ---------------------------------------------------------------- records (shared)
async function recordPicker(type, onPick, where) {
  const list = await get("/api/records", { type, limit: 500 });
  const t = el("table", {}, el("tr", {}, el("th", {}, "id"), el("th", {}, "where"), el("th", {}, "name")));
  for (const r of list.items) t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); onPick(r.id, r.where); } }, r.id)), el("td", {}, r.where), el("td", {}, r.name)));
  return el("div", {}, el("div", { class: "toolbar" }, el("button", { onclick: () => formModal(`New ${type}`, [["id", ""], ["where", where || S.area || "global"]],
    (v) => api("/api/record/create", { type, id: v.id, where: v.where }).then(() => onPick(v.id, v.where))) }, `+ New ${type}`), el("span", { class: "muted" }, `${list.total} records`)), t);
}

// ---------------------------------------------------------------- dialogue designer
async function viewDialogue() {
  const v = clear($("view"));
  v.append(await recordPicker("dialogue", editDialogue, "global"));
}
async function editDialogue(id, where) {
  const rec = await get("/api/record", { type: "dialogue", id, where });
  const data = JSON.parse(JSON.stringify(rec.data));
  data.nodes = data.nodes || {}; data.layout = data.layout || {};
  let selected = data.start || Object.keys(data.nodes)[0];
  const v = clear($("view"));
  const svg = el("svg:svg", { class: "map" }); const problems = el("div"); const previewBox = el("div");
  const save = async () => {
    try { await api("/api/record/set", { type: "dialogue", id, where, data }); toast("dialogue saved"); refreshBadge(); check(); } catch (e) { /* toast */ }
  };
  const check = async () => {
    const c = await get("/api/dialogue/check", { id, where });
    clear(problems).append(c.problems.length ? el("ul", {}, ...c.problems.map((p) => el("li", { class: "warn" }, `${p.node || ""}: ${p.problem}`))) : el("p", { class: "ok" }, "No problems."));
  };
  const draw = () => {
    clear(svg);
    const names = Object.keys(data.nodes);
    names.forEach((n, i) => { if (!data.layout[n]) data.layout[n] = { x: 40 + (i % 5) * 190, y: 40 + Math.floor(i / 5) * 120 }; });
    const pos = (n) => data.layout[n] || { x: 10, y: 10 };
    for (const n of names) {
      const node = data.nodes[n];
      const out = [...(node.choices || []).map((c) => [c.to || "end", "choice", c.text]), ...(node.redirect || []).map((r) => [r.to, "redirect", (r.if || []).join(", ")]), ...(node.next ? [[node.next, "next", "next"]] : [])];
      for (const [to, kind, label] of out) {
        if (!data.nodes[to]) continue;
        const a = pos(n), b = pos(to);
        svg.append(el("svg:path", { class: `edge ${kind}`, d: `M${a.x + 80},${a.y + 40} C${a.x + 80},${a.y + 90} ${b.x + 80},${b.y - 50} ${b.x + 80},${b.y}` }),
          el("svg:text", { class: "edgelabel", x: (a.x + b.x) / 2 + 80, y: (a.y + b.y) / 2 + 20 }, String(label).slice(0, 30)));
      }
    }
    for (const n of names) {
      const p = pos(n);
      const g = el("svg:g", { class: `node${n === data.start ? " start" : ""}${n === selected ? " sel" : ""}`, transform: `translate(${p.x},${p.y})`, "data-n": n },
        el("svg:rect", { width: 160, height: 40 }), el("svg:text", { x: 6, y: 16 }, n), el("svg:text", { x: 6, y: 32 }, String(data.nodes[n].text || "").slice(0, 24)));
      svg.append(g);
    }
  };
  let drag = null;
  svg.addEventListener("mousedown", (ev) => { const g = ev.target.closest("g.node"); if (g) { drag = { n: g.getAttribute("data-n"), x: ev.clientX, y: ev.clientY, o: { ...data.layout[g.getAttribute("data-n")] } }; } });
  svg.addEventListener("mousemove", (ev) => { if (!drag) return; data.layout[drag.n] = { x: drag.o.x + ev.clientX - drag.x, y: drag.o.y + ev.clientY - drag.y }; draw(); });
  svg.addEventListener("mouseup", () => { if (drag) { selected = drag.n; drag = null; draw(); nodeEditor(); } });
  const nodeEditor = () => {
    const box = clear($("inspector")); const n = data.nodes[selected];
    if (!n) { box.append(el("p", { class: "muted" }, "Select a node.")); return; }
    const txt = el("textarea", {}); txt.value = n.text || "";
    const json = (k) => { const t = el("textarea", {}); t.value = JSON.stringify(n[k] || [], null, 1); return t; };
    const choices = json("choices"), redirect = json("redirect"), effects = json("do");
    const next = el("input", { value: n.next || "" }), endBox = el("input", { type: "checkbox", checked: !!n.end });
    box.append(el("h2", {}, `Node ${selected}`), el("div", { class: "fields" }, el("label", {}, "text"), txt, el("label", {}, "choices"), choices,
      el("label", {}, "redirect"), redirect, el("label", {}, "do"), effects, el("label", {}, "next"), next, el("label", {}, "end"), endBox),
    el("p", { class: "muted" }, 'choices: [{"text":"…","to":"node","if":["flag:x","!quest:q","faction:g>=10","affinity>=5"],"do":["accept:q","charge:5"],"once":true}]'),
    el("div", { class: "row" }, el("button", { class: "primary", onclick: () => {
      try {
        n.text = txt.value; n.choices = JSON.parse(choices.value); n.redirect = JSON.parse(redirect.value); n.do = JSON.parse(effects.value);
        ["choices", "redirect", "do"].forEach((k) => { if (!n[k].length) delete n[k]; });
        n.next = next.value.trim() || undefined; if (!n.next) delete n.next; n.end = endBox.checked || undefined; if (!n.end) delete n.end;
      } catch (e) { return toast("invalid JSON in this node", true); }
      draw(); save();
    } }, "Apply & save"), el("button", { onclick: () => { data.start = selected; draw(); save(); } }, "Make start"),
    el("button", { class: "danger", onclick: () => { delete data.nodes[selected]; delete data.layout[selected]; selected = data.start; draw(); save(); } }, "Delete node")));
  };
  const state = el("textarea", {}); state.value = '{"flags": [], "quests_done": [], "quests_active": [], "money": 10, "affinity": 0, "items": [], "factions": {}}';
  let path = [];
  const preview = async () => {
    let st; try { st = JSON.parse(state.value); } catch (e) { return toast("state: invalid JSON", true); }
    const r = await api("/api/dialogue/preview", { id, where, state: st, path });
    clear(previewBox).append(el("pre", {}, r.transcript.join("\n")));
    if (r.choices) for (const [i, c] of r.choices.entries()) {
      const idx = r.choices.filter((x, j) => x.available && j < i).length + 1;
      previewBox.append(c.available ? el("button", { onclick: () => { path.push(idx); preview(); } }, c.text) : el("div", { class: "muted" }, `(hidden: ${c.text} — needs ${c.hidden_because.join(", ")})`));
    }
  };
  v.append(el("div", { class: "toolbar" }, el("strong", {}, `Dialogue ${id} (${where})`),
    el("button", { onclick: () => { const name = prompt("New node name:"); if (name) { data.nodes[name] = { text: "" }; selected = name; draw(); nodeEditor(); save(); } } }, "+ Node"),
    el("button", { onclick: save }, "Save layout"), el("button", { onclick: check }, "Check")), svg,
  el("div", { class: "cols" }, el("div", {}, el("h3", {}, "Problems"), problems),
    el("div", {}, el("h3", {}, "Preview (no effect on the world)"), el("label", {}, "Pretend player state", state),
      el("div", { class: "row" }, el("button", { onclick: () => { path = []; preview(); } }, "Start preview")), previewBox)));
  draw(); nodeEditor(); check();
}

// ---------------------------------------------------------------- quest designer
async function viewQuests() {
  const v = clear($("view"));
  v.append(await recordPicker("quest", editQuest));
  const c = await get("/api/quests/check");
  const svg = el("svg:svg", { class: "map" });
  const depth = {}; const byKey = Object.fromEntries(c.quests.map((x) => [x.key, x]));
  const incoming = {}; c.edges.forEach((e) => (incoming[e.to] = incoming[e.to] || []).push(e.from));
  const dep = (k, seen = new Set()) => { if (depth[k] !== undefined) return depth[k]; if (seen.has(k)) return 0; seen.add(k); depth[k] = Math.max(0, ...(incoming[k] || []).map((f) => dep(f, seen) + 1)); return depth[k]; };
  c.quests.forEach((x) => dep(x.key));
  const cols = {}; const pos = {};
  for (const x of c.quests) { const d = depth[x.key]; cols[d] = (cols[d] || 0) + 1; pos[x.key] = { x: 20 + d * 200, y: 20 + (cols[d] - 1) * 60 }; }
  for (const e of c.edges) { const a = pos[e.from], b = pos[e.to]; if (a && b) svg.append(el("svg:path", { class: "edge", d: `M${a.x + 160},${a.y + 18} L${b.x},${b.y + 18}` })); }
  const bad = new Set(c.problems.filter((p) => p.severity === "error").map((p) => p.quest));
  for (const x of c.quests) { const p = pos[x.key]; svg.append(el("svg:g", { class: `node${bad.has(x.key) ? " sel" : ""}`, transform: `translate(${p.x},${p.y})` }, el("svg:rect", { width: 160, height: 36 }), el("svg:text", { x: 6, y: 15 }, x.name.slice(0, 22)), el("svg:text", { x: 6, y: 30 }, `${x.key}${x.repeatable ? " ↻" : ""}`))); }
  v.append(el("h3", {}, "Quest chains (prerequisites → quests)"), svg, el("h3", {}, "Problems"),
    c.problems.length ? el("table", {}, ...c.problems.map((p) => el("tr", {}, el("td", { class: p.severity === "error" ? "error" : "warn" }, p.severity), el("td", {}, p.quest), el("td", {}, p.problem)))) : el("p", { class: "ok" }, "No problems found."));
}
async function editQuest(id, where) {
  const rec = await get("/api/record", { type: "quest", id, where });
  const box = clear($("inspector"));
  const d = rec.data;
  const f = (k, v) => { const t = el("textarea", {}); t.value = v; t.setAttribute("data-k", k); return t; };
  const name = el("input", { value: d.name || "" }), giver = el("input", { value: d.giver || "" }), summary = f("summary", d.summary || "");
  const objectives = f("objectives", (d.objectives || []).join("\n")), requires = f("requires", (d.requires || []).join("\n"));
  const steps = f("steps", (d.steps || []).join("\n")), rewards = f("rewards", JSON.stringify(d.rewards || {}, null, 1));
  const repeat = el("input", { type: "checkbox", checked: !!d.repeatable });
  box.append(el("h2", {}, `Quest ${id}`), el("p", { class: "muted" }, where),
    el("div", { class: "fields" }, el("label", {}, "name"), name, el("label", {}, "giver"), giver, el("label", {}, "summary"), summary, el("label", {}, "steps (one per line)"), steps,
      el("label", {}, "objectives (one per line)"), objectives, el("label", {}, "requires (one per line)"), requires, el("label", {}, "rewards"), rewards, el("label", {}, "repeatable"), repeat),
    el("p", { class: "muted" }, "objectives: visit:area:room · talk:area:npc · collect:area:item:3 · deliver:area:item:1 · flag:name — requires: quest:id · flag:name · faction:id>=50"),
    el("div", { class: "row" }, el("button", { class: "primary", onclick: async () => {
      let rw; try { rw = JSON.parse(rewards.value || "{}"); } catch (e) { return toast("rewards: invalid JSON", true); }
      const lines = (t) => t.value.split("\n").map((s) => s.trim()).filter(Boolean);
      const data = { ...d, name: name.value, giver: giver.value || undefined, summary: summary.value || undefined, steps: lines(steps), objectives: lines(objectives), requires: lines(requires), rewards: rw, repeatable: repeat.checked };
      for (const k of Object.keys(data)) if (data[k] === undefined || (Array.isArray(data[k]) && !data[k].length)) delete data[k];
      await api("/api/record/set", { type: "quest", id, where, data, etag: rec.etag }); toast("quest saved"); refreshBadge(); viewQuests();
    } }, "Save"), el("button", { class: "danger", onclick: () => confirm(`Delete quest ${id}?`) && api("/api/record/delete", { type: "quest", id, where }).then(viewQuests) }, "Delete")));
}

// ---------------------------------------------------------------- economy: shops (the Economy tab's "Shops" view)
async function ecoShops(v) {
  const e = await get("/api/economy", { limit: 200 });
  v.append(el("div", { class: "toolbar" }, el("strong", {}, "Economy"), el("span", { class: "muted" }, `currencies: ${e.currencies.join(", ")} · ${e.total} shops`)));
  const t = el("table", {}, el("tr", {}, ...["shop", "where", "stock / price", "wallet", "spent / budget", "restock", ""].map((h) => el("th", {}, h))));
  for (const s of e.items) {
    t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); editShop(s); } }, s.name)), el("td", {}, s.where),
      el("td", {}, ...s.items.map((i) => el("div", {}, `${i.name || i.proto}: ${i.stock ?? "∞"}${i.max ? "/" + i.max : ""} @ ${i.price ?? "?"}${s.dynamic ? ` (×${i.supply})` : ""}`))),
      el("td", {}, s.own_money ? String(s.wallet) : "∞"), el("td", {}, s.budget ? `${s.spent}/${s.budget}` : "-"), el("td", {}, s.restock_every ? `every ${s.restock_every}s` : "-"),
      el("td", {}, s.limited || s.own_money ? el("button", { onclick: () => api("/api/economy/restock", { shop: s.key }).then(() => showTab("economy")) }, "Restock now") : "")));
  }
  v.append(t, el("h3", {}, "Resource nodes"), el("table", {}, el("tr", {}, ...["area", "yields", "nodes", "quantity / max", "empty"].map((h) => el("th", {}, h))),
    ...e.resources.map((r) => el("tr", {}, el("td", {}, r.area), el("td", {}, r.yields), el("td", {}, String(r.nodes)), el("td", {}, `${r.quantity}/${r.max}`), el("td", {}, String(r.empty))))));
  const feed = el("table"); v.append(el("h3", {}, "Live activity"), feed);
  const refresh = async () => {
    const a = await get("/api/economy/activity", { limit: 50 });
    clear(feed).append(...a.events.map((x) => el("tr", {}, el("td", { class: "muted" }, x.at.slice(11, 19)), el("td", {}, x.event), el("td", {}, x.who || ""), el("td", {}, x.shop || x.item || ""), el("td", {}, x.total != null ? `${x.total} ${x.currency || ""}` : ""))));
  };
  refresh(); clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "economy" && S.ecoView === "shops") refresh(); }, 3000);
}
async function editShop(s) {
  const rec = await get("/api/record", { type: "shop", id: s.key.split(":").pop(), where: s.where });
  const box = clear($("inspector"));
  box.append(el("h2", {}, s.name), el("p", { class: "muted" }, "Economy fields: stock {\"area:item\": n}, max_stock, restock_every (s), restock_amount, wallet, budget, dynamic, elasticity, unlimited"),
    fieldsForm(rec.fields, (field, value) => api("/api/record/set", { type: "shop", id: rec.id, where: s.where, field, value }).then(() => { refreshBadge(); })));
}

// ---------------------------------------------------------------- mechanism designer
async function viewMechanisms() {
  const v = clear($("view"));
  const m = await get("/api/mechanisms", S.area ? { area: S.area } : {});
  const svg = el("svg:svg", { class: "map" });
  const pos = {}; m.mechanisms.forEach((x, i) => (pos[x.id] = { x: 30 + (i % 6) * 170, y: 30 + Math.floor(i / 6) * 90 }));
  for (const l of m.links) {
    const a = pos[l.from]; if (!a) continue;
    if (l.to && pos[l.to]) { const b = pos[l.to]; svg.append(el("svg:path", { class: "edge next", d: `M${a.x + 70},${a.y + 30} L${b.x + 70},${b.y}` }), el("svg:text", { class: "edgelabel", x: (a.x + b.x) / 2 + 70, y: (a.y + b.y) / 2 + 15 }, `${l.state}: ${l.signal}=${l.value}`)); }
    else if (l.exit) svg.append(el("svg:text", { class: "edgelabel", x: a.x, y: a.y + 52 }, `${l.state}: ${l.do} ${l.exit}`));
    else if (l.condition) svg.append(el("svg:text", { class: "edgelabel", x: a.x, y: a.y + 64 }, `${l.state}: ${l.set ? "set" : "clear"} ${l.condition}`));
  }
  for (const x of m.mechanisms) { const p = pos[x.id]; svg.append(el("svg:g", { class: "node", transform: `translate(${p.x},${p.y})` }, el("svg:rect", { width: 140, height: 36 }), el("svg:text", { x: 6, y: 15 }, x.name.slice(0, 20)), el("svg:text", { x: 6, y: 30 }, `${x.states.join("/")}${x.channel ? " ⟵" + x.channel : ""}`))); }
  const t = el("table", {}, el("tr", {}, el("th", {}, "mechanism"), el("th", {}, "states"), el("th", {}, "actions"), el("th", {}, "")));
  for (const x of m.mechanisms) t.append(el("tr", {}, el("td", {}, x.id), el("td", {}, x.states.join(", ")), el("td", {}, (x.actions || []).join(", ")),
    el("td", {}, el("button", { onclick: () => editMechanism(x) }, "Edit / preview"))));
  v.append(el("p", { class: "muted" }, "Linked mechanisms: an effect {\"signal\": \"ch\", \"value\": \"open\"} reaches every mechanism with channel \"ch\". Create mechanisms as object prototypes (Objects tab), then design them here."), svg, t);
}
function editMechanism(x) {
  const box = clear($("inspector"));
  const spec = el("textarea", {}); spec.value = JSON.stringify(x.spec, null, 1); spec.style.minHeight = "18em";
  const state = el("input", { value: x.spec.initial }), verb = el("input", { value: (x.actions || [])[0] || "" }); const out = el("pre");
  box.append(el("h2", {}, x.id), el("p", { class: "muted" }, "states, initial, actions {verb: {from, to, message, requires}}, effects {state: [...]}, channel, listen, durability, repair {items}, debris, furniture"),
    spec, el("div", { class: "row" }, el("button", { class: "primary", onclick: () => api("/api/proto/set", { id: x.id, field: "mechanism", value: spec.value }).then(() => { toast("mechanism saved"); refreshBadge(); viewMechanisms(); }) }, "Save")),
    el("h3", {}, "Preview"), el("div", { class: "fields" }, el("label", {}, "from state"), state, el("label", {}, "action"), verb),
    el("button", { onclick: async () => {
      let sp; try { sp = JSON.parse(spec.value); } catch (e) { return toast("invalid JSON", true); }
      const r = await api("/api/mechanism/preview", { id: x.id, spec: sp, state: state.value, verb: verb.value });
      out.textContent = `${r.result}\n` + r.steps.map((s) => s.effect ? `${"  ".repeat(s.depth + 1)}effect ${JSON.stringify(s.effect)}` : `${"  ".repeat(s.depth || 0)}${s.object}: ${s.from ? s.from + " → " : "→ "}${s.to}${s.via ? " (signal " + s.via + ")" : ""}`).join("\n");
    } }, "Preview"), out);
}

// ---------------------------------------------------------------- environment manager
async function viewEnvironment() {
  const v = clear($("view"));
  const e = await get("/api/environment", { limit: 200 });
  v.append(el("h3", {}, "Calendars"), el("table", {}, ...e.calendars.map((c) => el("tr", {}, el("td", {}, c.id), el("td", {}, `${c.time} · ${c.date} · ${c.season || ""} · ${c.phase}`), el("td", {}, `×${c.time_scale}`),
    el("td", {}, S.me.admin ? el("button", { onclick: () => formModal(`Set time (${c.id})`, [["hour", ""], ["day", ""], ["month", ""]], (val) => api("/api/environment/time", { calendar: c.id, hour: val.hour || undefined, day: val.day || undefined, month: val.month || undefined }).then(viewEnvironment)) }, "Set time") : "")))));
  v.append(el("h3", {}, "Weather regions"), el("table", {}, ...e.weather.map((w) => el("tr", {}, el("td", {}, w.region), el("td", {}, w.state), el("td", {}, w.climate || ""),
    el("td", {}, S.me.admin ? el("select", { onchange: (ev) => api("/api/environment/weather", { region: w.region, state: ev.target.value }).then(viewEnvironment) }, el("option", {}, "change…"), ...e.weather_states.map((s) => el("option", {}, s))) : "")))));
  v.append(el("h3", {}, "Conditions"), el("div", { class: "toolbar" }, el("button", { onclick: () => formModal("Set condition", [["scope", S.area ? `area:${S.area}` : "room:"], ["name", ""], ["intensity", "50"], ["seconds", ""]],
    (val) => api("/api/environment/condition", { ...val, seconds: val.seconds || undefined }).then(viewEnvironment)) }, "+ Condition"), el("span", { class: "muted" }, `${e.conditions.total} active · simulation ${JSON.stringify(e.dynamics)} · ${e.regenerating} resource nodes regrowing`)),
  el("table", {}, ...e.conditions.items.map((c) => el("tr", {}, el("td", {}, c.scope), el("td", {}, c.name), el("td", {}, String(c.value)), el("td", {}, c.simulated ? "simulated" : ""),
    el("td", {}, el("button", { onclick: () => api("/api/environment/condition", { scope: c.scope, name: c.name, clear: true }).then(viewEnvironment) }, "clear"))))));
  v.append(el("h3", {}, "Condition types (simulation)"), el("div", {}, await recordPicker("condition_type", (id, where) => editRecord("condition_type", id, where), "global")),
    el("pre", {}, JSON.stringify(e.condition_types, null, 1)));
  v.append(el("h3", {}, "World events"), el("div", {}, await recordPicker("event", (id, where) => editRecord("event", id, where), "global")),
    el("table", {}, ...e.events.map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.schedule || ""), el("td", {}, x.action || ""), el("td", {}, `fired ${x.fired}`),
      el("td", {}, S.me.admin ? el("button", { onclick: () => api("/api/environment/event", { id: x.id }).then(() => toast("fired")) }, "Fire now") : "")))));
}
async function editRecord(type, id, where) {
  const rec = await get("/api/record", { type, id, where });
  const box = clear($("inspector"));
  box.append(el("h2", {}, `${type} ${id}`), el("p", { class: "muted" }, where),
    fieldsForm(rec.fields, (field, value) => api("/api/record/set", { type, id, where, field, value }).then(() => refreshBadge())),
    el("button", { class: "danger", onclick: () => confirm(`Delete ${type} ${id}?`) && api("/api/record/delete", { type, id, where }).then(() => showTab(S.tab)) }, "Delete"));
}

// ---------------------------------------------------------------- statistics designer
// Definitions are global records (statistic, stat_category, rank_ladder, stat_modifier,
// stacking_policy, stat_policy): edits go to the geography draft and are reviewed,
// published and rolled back with it (Drafts → Geography draft).
const STAT_RECORD = { statistic: "statistics", stat_category: "categories", rank_ladder: "ladders",
  stat_modifier: "modifiers", stacking_policy: "stacking" };
async function viewStatistics() {
  const v = clear($("view"));
  S.statsView = S.statsView || "definitions";
  v.append(el("div", { class: "toolbar" }, ...[["definitions", "Definitions"], ["preview", "Calculation preview"], ["inspector", "Live inspector"]].map(([id, label]) =>
    el("button", { class: "tool" + (S.statsView === id ? " active" : ""), onclick: () => { S.statsView = id; showTab("statistics"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/stats/defs");
  S.statDefs = d;
  if (!d.pack_enabled) body.append(el("p", { class: "warn" }, "No content pack enables the statistics library (add \"rpg\", or a pack of your own, to game.content_packs). Records made here have no effect until one does."));
  ({ definitions: statDefinitions, preview: statPreview, inspector: statInspector })[S.statsView](body, d);
}
// Opens (creating if needed) the record that overrides or adds a definition, in the geography draft.
async function statRecord(type, id) {
  try { await api(`/api/record?${q({ type, id, where: "global" })}`, undefined, { quiet: true }); }
  catch (e) { if (e.status !== 404) return; await api("/api/record/create", { type, id, where: "global" }); }
  type === "rank_ladder" ? editLadder(id) : editRecord(type, id, "global");
  refreshBadge();
}
function statDefinitions(body, d) {
  const defs = d.draft || d.live;
  const origin = (o) => el("span", { class: "chip", title: "where this definition comes from" }, o || "?");
  body.append(el("p", { class: "muted" }, `${d.enabled ? "Enabled" : "Not enabled"} · definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const add = (type, label) => d.can_edit ? el("button", { onclick: () => formModal(`New ${label}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, `+ ${label}`) : "";
  const edit = (type, id) => d.can_edit ? el("button", { onclick: () => statRecord(type, id) }, "Edit") : "";
  const cats = Object.fromEntries(defs.categories.map((c) => [c.id, c.name]));
  body.append(el("h3", {}, "Statistics"), el("div", { class: "toolbar" }, add("statistic", "statistic")),
    el("table", {}, el("tr", {}, ...["", "name", "category", "start", "range", "ranks", "decimals", "origin", ""].map((h) => el("th", {}, h))),
      ...defs.statistics.map((st) => el("tr", { title: st.description }, el("td", {}, st.abbrev), el("td", {}, `${st.name} `, el("span", { class: "muted" }, st.id)),
        el("td", {}, cats[st.category] || st.category || "-"), el("td", {}, String(st.start)), el("td", {}, `${st.min}..${st.max}`),
        el("td", {}, st.ranks || "-"), el("td", {}, st.decimals == null ? "policy" : String(st.decimals)), el("td", {}, origin(st.origin)), el("td", {}, edit("statistic", st.id))))));
  body.append(el("h3", {}, "Categories"), el("div", { class: "toolbar" }, add("stat_category", "category")),
    el("table", {}, ...defs.categories.map((c) => el("tr", { title: c.description }, el("td", {}, c.name), el("td", { class: "muted" }, c.id),
      el("td", {}, defs.statistics.filter((st) => st.category === c.id).map((st) => st.abbrev).join(" ")), el("td", {}, origin(c.origin)), el("td", {}, edit("stat_category", c.id))))));
  body.append(el("h3", {}, "Rank ladders"), el("div", { class: "toolbar" }, add("rank_ladder", "rank ladder")));
  for (const l of defs.ladders) {
    const steps = l.kind === "levels" ? `${l.label.replace("%d", "1")} at ${l.start}, one every ${l.step}, up to ${l.label.replace("%d", l.max_level)}` : "";
    body.append(el("div", { class: "row" }, el("strong", {}, `${l.name} `), el("span", { class: "muted" }, l.id), origin(l.origin), edit("rank_ladder", l.id)),
      l.kind === "levels" ? el("p", {}, steps) : el("div", { class: "ladder" }, ...l.ranks.map(([n, t]) => el("span", { class: "chip", title: `from ${t}` }, `${n} ≥${t}`))));
  }
  body.append(el("h3", {}, "Modifier definitions"), el("div", { class: "toolbar" }, add("stat_modifier", "modifier definition")),
    defs.modifiers.length ? el("table", {}, el("tr", {}, ...["id", "statistic", "operation", "category", "stacking", "duration", "persistence", ""].map((h) => el("th", {}, h))),
      ...defs.modifiers.map((m) => el("tr", { title: m.description }, el("td", {}, m.id), el("td", {}, m.stat), el("td", {}, `${m.op} ${m.value}`),
        el("td", {}, m.category), el("td", {}, m.stacking), el("td", {}, m.duration == null ? "permanent" : `${m.duration}s`), el("td", {}, m.persistence), el("td", {}, edit("stat_modifier", m.id))))) : el("p", { class: "muted" }, "None."));
  body.append(el("h3", {}, "Stacking policies"), el("div", { class: "toolbar" }, add("stacking_policy", "stacking policy")),
    el("table", {}, ...defs.stacking.map((sp) => el("tr", {}, el("td", {}, sp.id), el("td", {}, `${sp.mode}${sp.max_stacks ? ` (max ${sp.max_stacks})` : ""}`), el("td", {}, `per ${sp.group_by}`), el("td", {}, origin(sp.origin)),
      el("td", {}, sp.origin === "engine" ? "" : edit("stacking_policy", sp.id))))));
  const pol = defs.policy;
  body.append(el("h3", {}, "Calculation"), el("p", {}, `natural = base + progression → ${pol.order.join(" → ")} (percent: ${pol.percent_mode}) → clamp → ${pol.rounding} to ${pol.decimals} decimals`),
    d.can_edit ? el("button", { onclick: () => statRecord("stat_policy", "default") }, "Edit calculation policy") : "");
}
async function editLadder(id) {
  const rec = await get("/api/record", { type: "rank_ladder", id, where: "global" });
  const box = clear($("inspector"));
  const live = (S.statDefs.draft || S.statDefs.live).ladders.find((l) => l.id === id);
  let rows = Object.entries(rec.data.thresholds || {});
  if (!rows.length && live && live.ranks) rows = live.ranks.map(([n, t]) => [n, t]);
  const table = el("table");
  const draw = () => {
    clear(table).append(el("tr", {}, el("th", {}, "rank"), el("th", {}, "from value"), el("th", {})));
    rows.forEach((r, i) => {
      const name = el("input", { value: r[0] }), at = el("input", { value: String(r[1]) });
      name.addEventListener("change", () => { r[0] = name.value.trim(); });
      at.addEventListener("change", () => { r[1] = Number(at.value); });
      table.append(el("tr", {}, el("td", {}, name), el("td", {}, at), el("td", {}, el("button", { onclick: () => { rows.splice(i, 1); draw(); } }, "remove"))));
    });
  };
  draw();
  box.append(el("h2", {}, `Rank ladder ${id}`), el("p", { class: "muted" }, "Ranks name ranges of values; the numbers stay authoritative. Kind \"levels\" uses start/step/max_level/label instead."),
    fieldsForm(rec.fields.filter((f) => f.name !== "thresholds"), (field, value) => api("/api/record/set", { type: "rank_ladder", id, where: "global", field, value }).then(() => refreshBadge())),
    el("h3", {}, "Thresholds"), table,
    el("div", { class: "row" }, el("button", { onclick: () => { rows.push(["", rows.length ? rows[rows.length - 1][1] + 10 : 0]); draw(); } }, "+ rank"),
      el("button", { class: "primary", onclick: async () => {
        const thresholds = Object.fromEntries(rows.filter((r) => r[0]).sort((a, b) => a[1] - b[1]));
        await api("/api/record/set", { type: "rank_ladder", id, where: "global", field: "thresholds", value: JSON.stringify(thresholds) });
        toast("ladder saved to the geography draft"); refreshBadge(); showTab("statistics");
      } }, "Save thresholds")),
    el("button", { class: "danger", onclick: () => confirm(`Delete the record for ${id}? (a content pack's ladder of that id stays)`) && api("/api/record/delete", { type: "rank_ladder", id, where: "global" }).then(() => showTab("statistics")) }, "Delete record"));
}
function statPreview(body, d) {
  const defs = d.draft || d.live;
  const stat = el("select", {}, ...defs.statistics.map((st) => el("option", { value: st.id }, `${st.abbrev} ${st.name}`)));
  const natural = el("input", { value: "" , placeholder: "natural (base) value" }), progression = el("input", { value: "0" });
  const entity = el("input", { value: S.statsEntity || "", placeholder: "or an NPC id / player name" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft });
  const mods = [{ op: "add", value: 10, priority: 0, stacking: "stack", category: "temporary", source: "preview" }];
  const table = el("table"), out = el("div");
  const draw = () => {
    clear(table).append(el("tr", {}, ...["operation", "value", "priority", "stacking", "category", "source", ""].map((h) => el("th", {}, h))));
    mods.forEach((m, i) => {
      const op = el("select", {}, ...d.ops.map((o) => el("option", { value: o }, o))); op.value = m.op;
      const st = el("select", {}, ...defs.stacking.map((x) => el("option", { value: x.id }, x.id))); st.value = m.stacking;
      const cat = el("input", { value: m.category }), src = el("input", { value: m.source });
      const val = el("input", { value: String(m.value) }), pri = el("input", { value: String(m.priority) });
      op.addEventListener("change", () => { m.op = op.value; }); st.addEventListener("change", () => { m.stacking = st.value; });
      val.addEventListener("change", () => { m.value = val.value; }); pri.addEventListener("change", () => { m.priority = pri.value; });
      cat.addEventListener("change", () => { m.category = cat.value; }); src.addEventListener("change", () => { m.source = src.value; });
      table.append(el("tr", {}, el("td", {}, op), el("td", {}, val), el("td", {}, pri), el("td", {}, st), el("td", {}, cat), el("td", {}, src),
        el("td", {}, el("button", { onclick: () => { mods.splice(i, 1); draw(); } }, "remove"))));
    });
  };
  const run = async () => {
    const req = { stat: stat.value, modifiers: mods.map((m, i) => ({ ...m, id: `preview${i + 1}` })), draft: useDraft.checked };
    if (natural.value.trim() !== "") { req.natural = natural.value; req.progression = progression.value; }
    if (entity.value.trim()) req.entity = entity.value.trim();
    const r = await api("/api/stats/preview", req);
    clear(out).append(el("p", {}, el("strong", {}, `natural ${r.natural}${r.natural_rank ? ` (${r.natural_rank})` : ""} → effective ${r.effective}${r.effective_rank ? ` (${r.effective_rank})` : ""}`)),
      el("table", {}, ...r.trace.map((t) => el("tr", {}, el("td", {}, t.step), el("td", {}, t.modifiers ? t.modifiers.join(", ") : (t.ignored ? `not counted: ${t.ignored.join(", ")}` : "")),
        el("td", {}, t.to !== undefined ? `${t.from} → ${t.to}` : String(t.value ?? ""))))));
  };
  draw();
  body.append(el("p", { class: "muted" }, "Nothing here changes the world. Modifiers are combined by their stacking policies, then applied operation by operation in the policy's order."),
    el("div", { class: "fields" }, el("label", {}, "statistic"), stat, el("label", {}, "natural"), natural, el("label", {}, "progression"), progression,
      el("label", {}, "entity"), entity, el("label", {}, "draft definitions"), useDraft),
    el("h3", {}, "Modifiers"), table, el("div", { class: "row" }, el("button", { onclick: () => { mods.push({ op: "percent", value: 10, priority: 0, stacking: "stack", category: "temporary", source: "preview" }); draw(); } }, "+ modifier"),
      el("button", { class: "primary", onclick: run }, "Calculate")), out);
}
function statInspector(body, d) {
  const who = el("input", { value: S.statsEntity || "", placeholder: "NPC id (n-…) or online player name" });
  const out = el("div");
  const load = async () => {
    S.statsEntity = who.value.trim();
    if (!S.statsEntity) return;
    const r = await get("/api/stats/entity", { id: S.statsEntity });
    clear(out).append(el("h3", {}, `${r.name} `, el("span", { class: "muted" }, `${r.kind} ${r.id}${r.proto ? ` · ${r.proto}` : ""}`)));
    const change = (changes) => api("/api/stats/entity", { id: S.statsEntity, changes }).then(load);
    if (!r.has_stats) {
      out.append(el("p", {}, "No statistics."), el("button", { onclick: () => change([{ op: "reset", what: "base" }]) }, "Give statistics (defaults)"));
      return;
    }
    const t = el("table", {}, el("tr", {}, ...["", "base", "progression", "natural", "modifiers", "effective", ""].map((h) => el("th", {}, h))));
    for (const st of r.stats) {
      const base = el("input", { value: String(st.base), title: st.base_overridden ? "set on this entity" : "from the prototype or the definition" });
      base.addEventListener("change", () => change([{ op: "base", stat: st.id, value: base.value }]));
      const prog = el("input", { value: String(st.progression) });
      prog.addEventListener("change", () => change([{ op: "set_progression", stat: st.id, value: prog.value }]));
      const mods = el("div", {}, ...st.modifiers.map((m) => el("div", { class: "chip", title: `${m.id} · ${m.category} · ${m.stacking}${m.priority ? ` · priority ${m.priority}` : ""}` },
        `${m.op} ${m.value} from ${m.source}${m.expires_in != null ? ` (${Math.round(m.expires_in)}s)` : ""} `,
        el("button", { onclick: () => change([{ op: "remove", modifier_id: m.id }]) }, "×"))));
      const trace = el("details", {}, el("summary", {}, "calculation"), el("pre", {}, st.trace.map((x) => `${x.step}: ${x.modifiers ? x.modifiers.join(", ") + " " : ""}${x.to !== undefined ? `${x.from} → ${x.to}` : (x.value ?? (x.ignored || []).join(", "))}`).join("\n")));
      t.append(el("tr", {}, el("td", { title: st.name }, st.abbrev), el("td", {}, base), el("td", {}, prog),
        el("td", {}, `${st.natural}${st.natural_rank ? ` ${st.natural_rank}` : ""}`), el("td", {}, mods),
        el("td", {}, el("strong", {}, `${st.effective}${st.effective_rank ? ` ${st.effective_rank}` : ""}`)), el("td", {}, trace)));
    }
    out.append(t);
    const defs = d.live;
    const ms = el("select", {}, ...defs.statistics.filter((x) => r.stats.some((y) => y.id === x.id)).map((x) => el("option", { value: x.id }, x.abbrev)));
    const op = el("select", {}, ...d.ops.map((o) => el("option", { value: o }, o)));
    const val = el("input", { value: "10" }), dur = el("input", { value: "", placeholder: "seconds (empty = permanent)" });
    const def = el("select", {}, el("option", { value: "" }, "(no definition)"), ...defs.modifiers.map((m) => el("option", { value: m.id }, m.id)));
    out.append(el("h3", {}, "Apply a modifier"), el("div", { class: "row" }, ms, op, val, dur, def,
      el("button", { onclick: () => {
        const m = def.value ? { definition: def.value } : { stat: ms.value, op: op.value, value: val.value };
        if (dur.value.trim()) m.duration = Number(dur.value);
        change([{ op: "apply", modifier: m }]);
      } }, "Apply")),
    el("div", { class: "row" }, el("button", { onclick: () => confirm("Remove all modifiers?") && change([{ op: "reset", what: "modifiers" }]) }, "Clear modifiers"),
      el("button", { onclick: () => confirm("Reset progression?") && change([{ op: "reset", what: "progression" }]) }, "Reset progression")),
    el("p", { class: "muted" }, "Every change is one audited transaction on the live entity (not a draft)."));
  };
  body.append(el("div", { class: "row" }, who, el("button", { class: "primary", onclick: load }, "Inspect")), out);
  if (S.statsEntity) load();
  clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "statistics" && S.statsView === "inspector" && S.statsEntity && !document.activeElement.closest("#view input, #view select")) load(); }, 3000);
}

// ---------------------------------------------------------------- resource designer
// Definitions are global records (rpg_resource, regen_policy) in the geography draft; NPC prototype
// resources are the prototype field "resources" (area drafts). The inspector changes live entities
// (and, for admins, players who are not in the game: their save file, under a lock).
async function viewResources() {
  const v = clear($("view"));
  S.resView = S.resView || "definitions";
  v.append(el("div", { class: "toolbar" }, ...[["definitions", "Definitions"], ["simulate", "Simulation"], ["inspector", "Live inspector"]].map(([id, label]) =>
    el("button", { class: "tool" + (S.resView === id ? " active" : ""), onclick: () => { S.resView = id; showTab("resources"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/resources/defs");
  S.resDefs = d;
  if (!d.pack_enabled) body.append(el("p", { class: "warn" }, "No content pack enables the RPG library (add \"resources\", or a pack of your own, to game.content_packs). Records made here have no effect until one does."));
  ({ definitions: resDefinitions, simulate: resSimulate, inspector: resInspector })[S.resView](body, d);
}
function resDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const add = (type, label) => d.can_edit ? el("button", { onclick: () => formModal(`New ${label}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, `+ ${label}`) : "";
  const edit = (type, id) => d.can_edit ? el("button", { onclick: () => statRecord(type, id) }, "Edit") : "";
  const origin = (o) => el("span", { class: "chip" }, o || "?");
  body.append(el("h3", {}, "Resources"), el("div", { class: "toolbar" }, add("rpg_resource", "resource")),
    el("table", {}, el("tr", {}, ...["", "name", "max", "start", "limit", "capacity policy", "recovery", "thresholds", "costs", "who", "origin", ""].map((h) => el("th", {}, h))),
      ...defs.resources.map((r) => el("tr", { title: r.description },
        el("td", {}, el("span", { class: "chip", style: `border-color:${r.color}` }, r.abbrev)), el("td", {}, `${r.name} `, el("span", { class: "muted" }, r.id)),
        el("td", {}, String(r.max)), el("td", {}, r.start), el("td", {}, `${r.min}..${r.limit}`), el("td", {}, r.capacity_policy),
        el("td", {}, r.regen || "none"), el("td", {}, (r.thresholds || []).map((t) => `${t.id} ${t.below ? "<" : ">"} ${t.at}${t.percent ? "%" : ""}${t.restrict.length ? ` (no ${t.restrict.join(", ")})` : ""}`).join("; ")),
        el("td", {}, Object.entries(r.costs || {}).map(([a, c]) => `${a} ${c}`).join(", ")),
        el("td", {}, [r.players ? "players" : "", r.npcs ? "all NPCs" : ""].filter(Boolean).join(", ") || "given"),
        el("td", {}, origin(r.origin)), el("td", {}, edit("rpg_resource", r.id))))));
  body.append(el("h3", {}, "Recovery policies"), el("div", { class: "toolbar" }, add("regen_policy", "recovery policy")),
    el("table", {}, el("tr", {}, ...["id", "recovery", "delay", "rest", "environment", "requires", "decay", "offline", ""].map((h) => el("th", {}, h))),
      ...defs.regen_policies.map((g) => el("tr", {}, el("td", {}, g.id),
        el("td", {}, g.interval ? `${g.amount} every ${g.interval}s` : `${g.rate}/s`), el("td", {}, g.delay ? `${g.delay}s` : "-"),
        el("td", {}, Object.entries(g.rest || {}).map(([k, f]) => `${k}×${f}`).join(" ")), el("td", {}, Object.entries(g.environment || {}).map(([k, f]) => `${k}×${f}`).join(" ")),
        el("td", {}, (g.requires || []).join(", ")), el("td", {}, g.decay ? `${g.decay}/s` : "-"),
        el("td", {}, g.offline ? `yes ×${g.offline_factor}` : "online only"), el("td", {}, edit("regen_policy", g.id))))));
  body.append(el("p", { class: "muted" }, "Thresholds and costs are objects: thresholds {\"exhausted\": {\"below\": \"5%\", \"restrict\": [\"move\"], \"flags\": [\"exhausted\"], \"message\": \"...\"}}, costs {\"move\": 1}. " +
    "NPC prototypes list theirs in the field \"resources\": {\"health\": {\"max\": 200, \"start\": \"full\"}, \"energy\": null}."));
}
function resSimulate(body, d) {
  const defs = d.draft || d.live;
  if (!defs.resources.length) { body.append(el("p", {}, "No resources.")); return; }
  const res = el("select", {}, ...defs.resources.map((r) => el("option", { value: r.id }, `${r.abbrev} ${r.name}`)));
  const start = el("input", { placeholder: "start value (empty: its start)" }), secs = el("input", { value: "120" });
  const pos = el("select", {}, ...["", "sit", "rest", "sleep"].map((x) => el("option", { value: x }, x || "standing")));
  const env = el("input", { value: "1" }), used = el("input", { type: "checkbox" }), useDraft = el("input", { type: "checkbox", checked: !!d.draft });
  const mods = []; const table = el("table"), out = el("div");
  const draw = () => {
    clear(table).append(el("tr", {}, ...["target", "operation", "value", "seconds", ""].map((h) => el("th", {}, h))));
    mods.forEach((m, i) => {
      const tg = el("select", {}, ...d.modifier_targets.map((x) => el("option", { value: x }, x))); tg.value = m.target;
      const op = el("select", {}, ...d.ops.map((x) => el("option", { value: x }, x))); op.value = m.op;
      const val = el("input", { value: String(m.value) }), dur = el("input", { value: m.duration || "" });
      tg.addEventListener("change", () => { m.target = tg.value; }); op.addEventListener("change", () => { m.op = op.value; });
      val.addEventListener("change", () => { m.value = val.value; }); dur.addEventListener("change", () => { m.duration = dur.value; });
      table.append(el("tr", {}, el("td", {}, tg), el("td", {}, op), el("td", {}, val), el("td", {}, dur), el("td", {}, el("button", { onclick: () => { mods.splice(i, 1); draw(); } }, "remove"))));
    });
  };
  const run = async () => {
    const req = { resource: res.value, seconds: secs.value, position: pos.value, environment_factor: env.value, just_used: used.checked, draft: useDraft.checked,
      modifiers: mods.map((m) => ({ target: m.target, op: m.op, value: m.value, source: "simulation", ...(m.duration ? { duration: Number(m.duration) } : {}) })) };
    if (start.value.trim()) req.start = start.value;
    const r = await api("/api/resources/simulate", req);
    const W = 560, H = 140, max = r.max || 1, last = r.samples[r.samples.length - 1];
    const pts = r.samples.map((s) => `${(s.t / last.t) * W},${H - (s.value / max) * H}`).join(" ");
    const svg = `<svg width="${W}" height="${H + 4}" viewBox="0 -2 ${W} ${H + 4}" role="img" aria-label="value over time"><rect width="${W}" height="${H}" fill="none" stroke="#444"/><polyline fill="none" stroke="currentColor" stroke-width="2" points="${pts}"/></svg>`;
    const chart = el("div"); chart.innerHTML = svg; // built from numbers only
    clear(out).append(el("p", {}, el("strong", {}, `${r.samples[0].value} → ${last.value} of ${r.max} after ${last.t}s`),
      el("span", { class: "muted" }, ` · ${r.rates[0]} ${r.rates[1]}${r.rates[2] ? ` every ${r.rates[2]}s` : "/s"}, decay ${r.rates[3]}/s, delay ${r.rates[4]}s`)), chart);
  };
  draw();
  body.append(el("p", { class: "muted" }, "Nothing here changes the world: the engine's own projection, on a stand-in."),
    el("div", { class: "fields" }, el("label", {}, "resource"), res, el("label", {}, "start"), start, el("label", {}, "seconds"), secs,
      el("label", {}, "position"), pos, el("label", {}, "environment factor"), env, el("label", {}, "just used (delay)"), used, el("label", {}, "draft definitions"), useDraft),
    el("h3", {}, "Modifiers"), table, el("div", { class: "row" }, el("button", { onclick: () => { mods.push({ target: "regen", op: "mult", value: 2 }); draw(); } }, "+ modifier"),
      el("button", { class: "primary", onclick: run }, "Simulate")), out);
}
function resInspector(body, d) {
  const who = el("input", { value: S.resEntity || "", placeholder: "NPC id (n-…) or player name (admins: also offline)" });
  const out = el("div");
  const load = async () => {
    S.resEntity = who.value.trim();
    if (!S.resEntity) return;
    const r = await get("/api/resources/entity", { id: S.resEntity });
    clear(out).append(el("h3", {}, `${r.name} `, el("span", { class: "muted" }, `${r.kind} ${r.id}${r.proto ? ` · ${r.proto}` : ""}${r.offline ? " · not in the game (save file)" : ""}`)));
    const change = (changes) => api("/api/resources/entity", { id: S.resEntity, changes }).then(load);
    if (!r.has_resources) { out.append(el("p", {}, "No resources.")); return; }
    const t = el("table", {}, el("tr", {}, ...["", "value", "maximum", "base max", "recovery", "thresholds", "modifiers", ""].map((h) => el("th", {}, h))));
    for (const x of r.resources) {
      const val = el("input", { value: String(Math.round(x.value * 1000) / 1000) });
      val.addEventListener("change", () => change([{ op: "set", resource: x.id, value: val.value }]));
      const base = el("input", { value: String(x.base_max) });
      base.addEventListener("change", () => change([{ op: "max", resource: x.id, value: base.value.trim() === "" ? null : base.value }]));
      const mods = el("div", {}, ...x.modifiers.map((m) => el("div", { class: "chip", title: m.id }, `${m.target} ${m.op} ${m.value} from ${m.source}${m.expires_in != null ? ` (${Math.round(m.expires_in)}s)` : ""} `,
        el("button", { onclick: () => change([{ op: "remove", modifier_id: m.id }]) }, "×"))));
      t.append(el("tr", {}, el("td", { title: x.name }, x.abbrev), el("td", {}, val), el("td", {}, el("strong", {}, String(x.max))), el("td", {}, base),
        el("td", {}, `${x.regen.per_second >= 0 ? "+" : ""}${x.regen.per_second}/s`), el("td", {}, x.thresholds.join(", ")), el("td", {}, mods),
        el("td", {}, el("button", { onclick: () => confirm(`Reset ${x.name}?`) && change([{ op: "reset", resource: x.id }]) }, "reset"))));
    }
    out.append(t);
    if (r.flags && r.flags.length) out.append(el("p", {}, `flags: ${r.flags.join(", ")}`));
    const rs = el("select", {}, ...r.resources.map((x) => el("option", { value: x.id }, x.abbrev)));
    const tg = el("select", {}, ...d.modifier_targets.map((x) => el("option", { value: x }, x)));
    const op = el("select", {}, ...d.ops.map((o) => el("option", { value: o }, o)));
    const mv = el("input", { value: "10" }), dur = el("input", { placeholder: "seconds (empty = permanent)" });
    const amt = el("input", { value: "10" });
    out.append(el("h3", {}, "Change"), el("div", { class: "row" }, rs, amt,
      el("button", { onclick: () => change([{ op: "consume", resource: rs.value, value: amt.value }]) }, "Consume"),
      el("button", { onclick: () => change([{ op: "restore", resource: rs.value, value: amt.value }]) }, "Restore")),
      el("div", { class: "row" }, tg, op, mv, dur, el("button", { onclick: () => {
        const m = { resource: rs.value, target: tg.value, op: op.value, value: mv.value };
        if (dur.value.trim()) m.duration = Number(dur.value);
        change([{ op: "apply", modifier: m }]);
      } }, "Apply modifier")),
      el("p", { class: "muted" }, "Every change is one audited transaction" + (r.offline ? " written to the save file (refused if the player logs in meanwhile)." : " on the live entity (not a draft).")));
  };
  body.append(el("div", { class: "row" }, who, el("button", { class: "primary", onclick: load }, "Inspect")), out);
  if (S.resEntity) load();
  clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "resources" && S.resView === "inspector" && S.resEntity && !document.activeElement.closest("#view input, #view select")) load(); }, 3000);
}

// ---------------------------------------------------------------- equipment, crafting and sets
// Definitions are global records (item_category, equip_slot, ..., loot_table, gear_policy) in the geography
// draft; item prototypes keep theirs in the field "gear". Previews never change the world. The inspector's
// edits are audited transactions on live entities.
async function viewEquipment() {
  const v = clear($("view"));
  S.gearView = S.gearView || "definitions";
  const views = [["definitions", "Definitions"], ["item", "Item preview"], ["sets", "Sets"], ["crafting", "Crafting"],
    ["enhance", "Enhancements"], ["advancement", "Advancement"], ["resonance", "Resonance"], ["ranks", "Ranks"], ["loot", "Loot"], ["inspector", "Live inspector"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.gearView === id ? " active" : ""), onclick: () => { S.gearView = id; showTab("equipment"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/gear/defs");
  S.gearDefs = d;
  if (!d.pack_enabled) body.append(el("p", { class: "warn" }, "No content pack declares equipment definitions (add \"equipment\", or a pack of your own, to game.content_packs)."));
  ({ definitions: gearDefinitions, item: gearItemPreview, sets: gearSetPreview, crafting: gearCraftPreview, enhance: gearEnhancePreview,
     advancement: gearAdvancePreview, resonance: gearResonancePreview, ranks: gearRankPreview, loot: gearLootPreview, inspector: gearInspector })[S.gearView](body, d);
}
function gearDefsOf(d) { return d.draft || d.live; }
function gearDefinitions(body, d) {
  const defs = gearDefsOf(d);
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("gear_policy", "default") }, "Policy…")));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "gear_policy") continue;
    const list = defs[type] || [];
    const det = el("details", {}, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, gearSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
}
function gearSummary(type, x) {
  switch (type) {
    case "item_category": return [x.parent && `under ${x.parent}`, x.stackable && `stacks of ${x.stack_limit || "?"}`, x.slots && `slots ${x.slots.map((a) => a.join("+")).join(" | ")}`].filter(Boolean).join(", ");
    case "body_layout": return Object.entries(x.resolved || {}).map(([s, n]) => n > 1 ? `${s} x${n}` : s).join(", ");
    case "material": return ["weight", "hardness", "durability", "value"].map((k) => x[k] != null && `${k} ${x[k]}`).filter(Boolean).join(", ");
    case "quality_level": case "rarity_level": return `rank ${x.rank ?? 0}, value x${x.value ?? 1}${x.power ? `, power x${x.power}` : ""}`;
    case "item_set": return `${x.pieces.length} pieces, bonuses at ${Object.keys(x.bonuses).join(", ")} (${x.mode || "cumulative"})`;
    case "recipe": return `${x.discipline || ""} ${x.station ? `at ${x.station}` : ""} ${x.duration ? `${x.duration}s` : ""}`;
    case "loot_table": return `${(x.entries || []).length} entries${x.guaranteed ? `, ${x.guaranteed.length} guaranteed` : ""}`;
    case "weapon_class": return `${x.hands ?? 1}-handed, ${Object.entries(x.profiles || {}).map(([n, p]) => (p && p.noun ? `${n} (${p.noun})` : n)).join(", ")}`;
    case "enhancement": return [x.kind, x.schema && `tiers: ${x.schema}`, x.tiers && `${x.tiers.length} tiers`, `max ${x.max_level || "?"}`,
      x.resources && `costs ${Object.keys(x.resources).join(", ")}`, x.attributes && `${x.attributes.length} attributes`,
      (x.service_required || x.services) && "service", x.transfer && "transferable", x.duration && `${x.duration}s job`].filter(Boolean).join(", ");
    case "advancement_schema": return `${(x.tiers || []).map((t) => t.name || t.key).join(" → ")}${x.levels_per_tier ? `, ${x.levels_per_tier} levels each` : ""}`;
    case "advancement_resource": return [x.capacity != null && `holds ${x.capacity}`, `overflow ${x.overflow || "refuse"}`,
      x.conversions && `converts to ${Object.keys(x.conversions).join(", ")}`, x.experience && `from ${x.experience.resource}`].filter(Boolean).join(", ");
    case "advancement_service": return [`${(x.tracks || []).join(", ")}`, x.npcs && `by ${x.npcs.join(", ")}`, x.stations && `at ${x.stations.join(", ")}`,
      x.performer && "qualified players", x.fee && `fee ${Object.keys(x.fee).join(", ")}`].filter(Boolean).join("; ");
    case "equipment_rank": return `${x.measures || "armor"}: ${(x.ranks || []).map((r) => `${r.name || r.id} ${r.min}`).join(" → ")}` +
      `${x.leaderboard ? ", leaderboard" : ""}${(x.ranks || []).some((r) => (r.effects || []).length) ? ", appearance effects" : ""}`;
    case "resonance_category": return `thresholds ${Object.keys(x.thresholds || {}).join(", ")}${x.progressive ? `, every ${x.progressive.every}` : ""}${x.min_items ? `, ${x.min_items}+ items` : ""}`;
    default: return "";
  }
}
function gearOpts(list, blank) { return [...(blank ? [el("option", { value: "" }, blank)] : []), ...list.map((x) => el("option", { value: x.id }, `${x.name || x.id}`))]; }
function gearItemPreview(body, d) {
  const defs = gearDefsOf(d);
  const proto = el("input", { value: S.gearProto || "", placeholder: "item prototype id (area:key)" });
  const mat = el("select", {}, ...gearOpts(defs.material, "(its own material)"));
  const qual = el("select", {}, ...gearOpts(defs.quality_level, "(its own quality)"));
  const rar = el("select", {}, ...gearOpts(defs.rarity_level, "(its own rarity)"));
  const dur = el("input", { placeholder: "durability (empty: full)" });
  const out = el("div");
  const run = async () => {
    S.gearProto = proto.value.trim();
    const req = { proto: S.gearProto, material: mat.value, quality: qual.value, rarity: rar.value, draft: !!d.draft };
    if (dur.value.trim()) req.durability = dur.value;
    const r = await api("/api/gear/preview/item", req);
    const v = r.view, b = r.base;
    const row = (k, a, c) => el("tr", {}, el("td", {}, k), el("td", {}, String(a ?? "")), el("td", { class: a !== c ? "warn" : "muted" }, String(c ?? "")));
    clear(out).append(el("h3", {}, v.name), el("table", {}, el("tr", {}, el("th", {}, ""), el("th", {}, "previewed"), el("th", {}, "prototype as is")),
      row("quality", v.quality, b.quality), row("rarity", v.rarity, b.rarity), row("material", JSON.stringify(v.materials), JSON.stringify(b.materials)),
      row("weight", v.weight, b.weight), row("value", v.value, b.value), row("durability", v.max_durability && `${v.durability}/${v.max_durability}`, b.max_durability && `${b.durability}/${b.max_durability}`),
      row("condition", v.condition, b.condition), row("functional", v.functional, b.functional), row("power", v.power, b.power),
      row("slots", (v.slots || []).map((a) => a.join("+")).join(" | "), (b.slots || []).map((a) => a.join("+")).join(" | ")),
      row("modifiers", (v.mods || []).map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", "), (b.mods || []).map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", ")),
      row("sets", (v.sets || []).join(", "), (b.sets || []).join(", ")),
      row("in combat", Object.entries(r.strike_nouns || {}).map(([n, w]) => (n === w ? n : `${n}: "${w}"`)).join(", "), "")),
      v.weapon ? el("pre", {}, JSON.stringify(v.weapon, null, 1)) : "", v.armor ? el("pre", {}, JSON.stringify(v.armor, null, 1)) : "");
  };
  body.append(el("p", { class: "muted" }, "An item as the game computes it from its prototype, materials, quality, rarity and condition. Nothing is created."),
    el("div", { class: "fields" }, el("label", {}, "prototype"), proto, el("label", {}, "material"), mat, el("label", {}, "quality"), qual,
      el("label", {}, "rarity"), rar, el("label", {}, "durability"), dur), el("button", { class: "primary", onclick: run }, "Preview"), out);
  if (S.gearProto) run();
}
function gearSetPreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.item_set.length) { body.append(el("p", {}, "No item sets.")); return; }
  const sel = el("select", {}, ...gearOpts(defs.item_set));
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/set", { set: sel.value, draft: !!d.draft });
    clear(out).append(el("p", {}, `${r.set.name || r.set.id}: ${r.set.mode || "cumulative"}, ${r.set.duplicates || "unique"} pieces` +
      (r.set.min_quality ? `, quality ${r.set.min_quality}+` : "") + (r.set.min_condition ? `, condition ${r.set.min_condition}%+` : "")),
      el("ul", {}, ...r.set.pieces.map((p) => el("li", {}, `${p.name || p.key}: ${[...p.protos, ...(p.tags || []).map((t) => `#${t}`)].join(" or ")}${p.slot ? ` (${p.slot})` : ""}`))),
      el("table", {}, el("tr", {}, el("th", {}, "pieces"), el("th", {}, "bonuses"), el("th", {}, "modifiers"), el("th", {}, "unlocks")),
        ...r.rows.map((x) => el("tr", {}, el("td", {}, String(x.pieces)), el("td", {}, x.thresholds.join(", ") || "—"),
          el("td", {}, x.mods.map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", ")), el("td", {}, x.unlocks.join(", "))))));
  };
  sel.addEventListener("change", run);
  body.append(el("div", { class: "row" }, sel), out); run();
}
function gearCraftPreview(body, d) {
  const defs = gearDefsOf(d);
  const sel = el("select", {}, ...gearOpts(defs.recipe));
  const who = el("input", { placeholder: "entity (NPC id or player) to check requirements for (optional)" });
  const samples = el("input", { value: "2000" }), seed = el("input", { value: "1" });
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/recipe", { recipe: sel.value, entity: who.value.trim(), samples: samples.value, seed: seed.value });
    const W = 400;
    const bars = Object.entries(r.odds).map(([t, pct]) => el("div", { class: "row" }, el("span", { style: "width:7em;display:inline-block" }, t),
      el("span", { style: `display:inline-block;height:10px;width:${Math.round(W * pct / 100)}px;background:currentColor` }), ` ${pct}%`));
    clear(out).append(el("p", {}, `needs: ${r.inputs.join(", ") || "nothing"}`),
      r.plan ? el("p", { class: r.plan.problems.length ? "warn" : "" }, r.plan.problems.length ? r.plan.problems.join(" ") : `can be made now${r.plan.station ? ` at ${r.plan.station}` : ""}`) : "",
      el("h3", {}, "Outcomes"), ...bars, r.odds_note ? el("p", { class: "muted" }, r.odds_note) : "",
      el("p", { class: "muted" }, `thresholds: ${Object.entries(r.thresholds).map(([k, v]) => `${k} ${v}`).join(", ")}`));
  };
  body.append(el("div", { class: "fields" }, el("label", {}, "recipe"), sel, el("label", {}, "for"), who, el("label", {}, "samples"), samples, el("label", {}, "seed"), seed),
    el("button", { class: "primary", onclick: run }, "Simulate"), el("p", { class: "muted" }, "Seeded rolls: the same seed gives the same odds. Nothing is made."), out);
}
function gearEnhancePreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.enhancement.length) { body.append(el("p", {}, "No enhancements.")); return; }
  const sel = el("select", {}, ...gearOpts(defs.enhancement));
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/enhancement", { enhancement: sel.value, draft: !!d.draft });
    clear(out).append(el("p", {}, `${r.enhancement.kind || ""} · on failure: ${r.enhancement.on_failure || "none"} · ${r.enhancement.reversible ? "reversible" : "permanent"}`),
      el("table", {}, el("tr", {}, el("th", {}, "level"), el("th", {}, "chance"), el("th", {}, "total modifiers")),
        ...r.levels.map((l) => el("tr", {}, el("td", {}, String(l.level)), el("td", {}, `${Math.round(l.chance * 100)}%`),
          el("td", {}, l.mods.map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", "))))));
  };
  sel.addEventListener("change", run);
  body.append(sel, out); run();
}
// Equipment advancement (docs/ADVANCEMENT.md): an item from a prototype
// taken through a track's levels (costs per level, tiers, chance) and the
// item before and after; resonance for items worn together. Nothing is
// created; draft definitions when a geography draft is open.
function gearAdvancePreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.enhancement.length) { body.append(el("p", {}, "No advancement tracks (enhancements).")); return; }
  const proto = el("input", { value: S.advProto || "", placeholder: "item prototype id (area:key)" });
  const track = el("select", {}, ...gearOpts(defs.enhancement));
  if (S.advTrack) track.value = S.advTrack;
  const from = el("input", { value: S.advFrom || "0", size: 4 }), to = el("input", { value: S.advTo || "5", size: 4 });
  const qual = el("select", {}, ...gearOpts(defs.quality_level, "(its own quality)"));
  const out = el("div");
  const cost = (m) => Object.entries(m || {}).map(([k, v]) => `${Math.round(v * 100) / 100} ${k}`).join(", ");
  const run = async () => {
    Object.assign(S, { advProto: proto.value.trim(), advTrack: track.value, advFrom: from.value, advTo: to.value });
    const r = await api("/api/gear/preview/advancement", { proto: S.advProto, track: track.value, from: from.value, to: to.value, quality: qual.value, draft: !!d.draft });
    const diff = [];
    const walk = (a, b, pre) => {
      for (const k of new Set([...Object.keys(a || {}), ...Object.keys(b || {})])) {
        const x = (a || {})[k], y = (b || {})[k];
        if (JSON.stringify(x) === JSON.stringify(y) || k === "level") continue;
        if (x && y && typeof x === "object" && !Array.isArray(x)) walk(x, y, `${pre}${k}.`);
        else diff.push(el("tr", {}, el("td", {}, `${pre}${k}`), el("td", {}, JSON.stringify(x ?? "—")), el("td", {}, JSON.stringify(y ?? "—"))));
      }
    };
    walk(r.before, r.after, "");
    clear(out).append(
      r.eligible ? "" : el("p", { class: "warn" }, `Not eligible: ${r.why}`),
      el("p", {}, `${r.track.name || r.track.id}: levels ${r.from} → ${r.to} (most ${r.max})`),
      r.tiers.length ? el("p", { class: "muted" }, `tiers: ${r.tiers.map((t) => `${t.name} ${t.min}-${t.max}${t.scale ? ` ×${t.scale}` : ""}`).join(" · ")}`) : "",
      el("table", {}, el("tr", {}, ...["level", "tier", "chance", "on failure", "materials", "money", "resources", "service"].map((h) => el("th", {}, h))),
        ...r.levels.map((l) => el("tr", {}, el("td", {}, String(l.level)), el("td", {}, l.tier || ""), el("td", {}, `${Math.round(l.chance * 100)}%`),
          el("td", {}, l.on_failure), el("td", {}, l.materials.join(", ")), el("td", {}, cost(l.money)), el("td", {}, cost(l.resources)),
          el("td", {}, (l.service || []).join(" or "))))),
      el("p", {}, `in all: ${[cost(r.totals.money), cost(r.totals.resources)].filter(Boolean).join("; ") || "materials only"}`),
      el("h3", {}, "Before and after"),
      diff.length ? el("table", {}, el("tr", {}, el("th", {}, "attribute"), el("th", {}, `level ${r.from}`), el("th", {}, `level ${r.to}`)), ...diff)
        : el("p", { class: "muted" }, "No attribute changes."));
  };
  body.append(el("div", { class: "fields" }, el("label", {}, "prototype"), proto, el("label", {}, "track"), track,
    el("label", {}, "from level"), from, el("label", {}, "to level"), to, el("label", {}, "quality"), qual),
    el("button", { class: "primary", onclick: run }, "Preview"), out);
  if (S.advProto) run();
}
function gearResonancePreview(body, d) {
  const defs = gearDefsOf(d);
  if (!(defs.resonance_category || []).length) { body.append(el("p", {}, "No resonance categories.")); return; }
  const rows = el("div");
  const tracks = defs.enhancement.map((t) => t.id);
  const addRow = (proto = "", levels = "", slots = "") => {
    const p = el("input", { value: proto, placeholder: "prototype (area:key)" });
    const l = el("input", { value: levels, placeholder: `levels, e.g. ${tracks[0] || "track"}=5` });
    const s = el("input", { value: slots, placeholder: "slots (empty: its first)" });
    const row = el("div", { class: "row" }, p, l, s, el("button", { onclick: () => row.remove() }, "×"));
    row.read = () => ({ proto: p.value.trim(), slots: s.value.split(/[\s,]+/).filter(Boolean),
      levels: Object.fromEntries(l.value.split(/[\s,]+/).filter((x) => x.includes("=")).map((x) => { const [k, v] = x.split("="); return [k, Number(v)]; })) });
    rows.append(row);
  };
  (S.resRows || [["", "", ""], ["", "", ""]]).forEach((r) => addRow(...r));
  const out = el("div");
  const run = async () => {
    const items = [...rows.children].map((r) => r.read()).filter((x) => x.proto);
    S.resRows = items.map((x) => [x.proto, Object.entries(x.levels).map(([k, v]) => `${k}=${v}`).join(" "), x.slots.join(" ")]);
    const r = await api("/api/gear/preview/resonance", { items, draft: !!d.draft });
    clear(out).append(...r.categories.map((c) => el("div", {},
      el("h3", {}, `${c.category.name || c.category.id}: ${Math.round(c.points * 100) / 100} points${c.enough ? "" : ` (needs ${c.category.min_items} items)`}`),
      el("table", {}, el("tr", {}, el("th", {}, "item"), el("th", {}, "points"), el("th", {}, "weight"), el("th", {}, "slots")),
        ...c.items.map((i) => el("tr", {}, el("td", { title: i.proto }, i.name), el("td", {}, String(i.points)), el("td", {}, `×${i.weight}`), el("td", {}, i.slots.join("+"))))),
      el("p", {}, `reached: ${c.thresholds.join(", ") || "none"}${c.next ? ` · next at ${c.next}` : ""}${c.steps ? ` · ${c.steps} progressive steps` : ""}`),
      el("ul", {}, ...c.bonuses.map((b) => el("li", {}, `${b.points}: ${b.name || ""} ${(b.mods || []).map((m) => `${m.stat || m.resource} ${m.op || "add"} ${m.value}`).join(", ")}` +
        `${(b.unlocks || []).length ? ` · unlocks ${b.unlocks.join(", ")}` : ""}${b.per_item ? " · per item" : ""}`))),
      c.requires ? el("p", { class: "muted" }, `the wearer must meet: ${JSON.stringify(c.requires)}`) : "")));
  };
  body.append(el("p", { class: "muted" }, "Items worn together, with their track levels: what each adds, and the bonuses the total unlocks."),
    rows, el("div", { class: "row" }, el("button", { onclick: () => addRow() }, "+ item"), el("button", { class: "primary", onclick: run }, "Calculate")), out);
}
// (1.0.0) Equipment ranks: the formula, thresholds and effects of each
// track (edited as equipment_rank records), tried on items worn together
// or on a live character or NPC. Ranks change no numbers unless the gear
// policy's rank_bonuses says so.
function gearRankPreview(body, d) {
  const defs = gearDefsOf(d);
  const list = defs.equipment_rank || [];
  if (!list.length) { body.append(el("p", {}, "No equipment ranks (add the \"ranks\" content pack, or an equipment_rank record).")); return; }
  const tracks = defs.enhancement.map((t) => t.id);
  body.append(el("h3", {}, "Ranks"), el("table", {}, el("tr", {}, ...["id", "measures", "factors", "thresholds", "effects", ""].map((h) => el("th", {}, h))),
    ...list.map((t) => el("tr", {}, el("td", {}, t.name || t.id), el("td", {}, t.measures || "armor"),
      el("td", { class: "muted" }, Object.entries(t.factors || {}).map(([k, v]) => `${k} ${typeof v === "object" ? Object.entries(v).map(([a, b]) => `${a}=${b}`).join(" ") : v}`).join("; ")),
      el("td", {}, (t.ranks || []).map((r) => `${r.name || r.id} ${r.min}`).join(" → ")),
      el("td", { class: "muted" }, (t.ranks || []).flatMap((r) => (r.effects || []).map((e) => `${r.id}: ${e}`)).join(", ") || "none"),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord("equipment_rank", t.id) }, "Edit") : "")))),
    el("p", { class: "muted" }, "Rank effects are appearance effects (Appearance → Designer); a rank's \"effects\" list names them. " +
      "Ranks change no numbers unless the gear policy's rank_bonuses is on."));
  const rows = el("div");
  const addRow = (proto = "", levels = "", slots = "") => {
    const p = el("input", { value: proto, placeholder: "prototype (area:key)" });
    const l = el("input", { value: levels, placeholder: `levels, e.g. ${tracks[0] || "track"}=5` });
    const s = el("input", { value: slots, placeholder: "slots (empty: its first)" });
    const row = el("div", { class: "row" }, p, l, s, el("button", { onclick: () => row.remove() }, "×"));
    row.read = () => ({ proto: p.value.trim(), slots: s.value.split(/[\s,]+/).filter(Boolean),
      levels: Object.fromEntries(l.value.split(/[\s,]+/).filter((x) => x.includes("=")).map((x) => { const [k, v] = x.split("="); return [k, Number(v)]; })) });
    rows.append(row);
  };
  (S.rankRows || [["", "", ""], ["", "", ""]]).forEach((r) => addRow(...r));
  const who = el("input", { value: S.rankWho || "", placeholder: "or a live NPC id / player name" });
  const out = el("div");
  const show = (r) => clear(out).append(...(r.enabled ? [] : [el("p", { class: "warn" }, "Equipment ranks are off (gear policy ranks: false): players see none of this.")]),
    ...(r.who ? [el("p", { class: "muted" }, `${r.who.name} (${r.who.kinds.join(", ")})`)] : []), ...r.tracks.map((t) => el("div", {},
    el("h3", {}, `${t.track.name || t.track.id}: ${t.rank_name} `, el("span", { class: "muted" }, `score ${t.score}${t.next ? ` · ${t.next} at ${t.next_at}` : ""}`)),
    el("table", {}, el("tr", {}, ...(t.track.measures === "weapon" ? ["item", "score", "rank", "slots"] : ["item", "score", "weight", "adds", "slots"]).map((h) => el("th", {}, h))),
      ...t.items.map((i) => el("tr", {}, el("td", { title: i.proto || "" }, i.name), el("td", {}, String(i.score)),
        ...(t.track.measures === "weapon" ? [el("td", {}, i.rank || "unranked")] : [el("td", {}, `×${i.weight}`), el("td", {}, String(i.adds))]),
        el("td", {}, (i.slots || []).join("+"))))),
    t.look ? el("p", {}, el("em", {}, t.look)) : "",
    el("p", { class: "muted" }, `effects: ${t.effects.join(", ") || "none"}${t.bonuses.length ? ` · bonuses: ${t.bonuses.map((m) => `${m.stat || m.resource} ${m.value}`).join(", ")}` : ""}`))));
  const run = async () => {
    const items = [...rows.children].map((r) => r.read()).filter((x) => x.proto);
    S.rankRows = items.map((x) => [x.proto, Object.entries(x.levels).map(([k, v]) => `${k}=${v}`).join(" "), x.slots.join(" ")]);
    show(await api("/api/gear/preview/ranks", { items, draft: !!d.draft }));
  };
  const live = async () => { S.rankWho = who.value.trim(); if (S.rankWho) show(await api("/api/gear/preview/ranks", { id: S.rankWho, draft: !!d.draft })); };
  body.append(el("h3", {}, "Try it"), el("p", { class: "muted" }, "Items worn together, with their track levels: each item's score, the total, and the rank it reaches."),
    rows, el("div", { class: "row" }, el("button", { onclick: () => addRow() }, "+ item"), el("button", { class: "primary", onclick: run }, "Calculate")),
    el("div", { class: "row" }, who, el("button", { onclick: live }, "Live ranks")), out);
}
function gearLootPreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.loot_table.length) { body.append(el("p", {}, "No loot tables.")); return; }
  const sel = el("select", {}, ...gearOpts(defs.loot_table));
  const samples = el("input", { value: "5000" }), seed = el("input", { value: "1" });
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/loot", { table: sel.value, samples: samples.value, seed: seed.value });
    clear(out).append(el("p", {}, `${r.samples} rolls: nothing at all ${r.nothing}%`),
      el("table", {}, el("tr", {}, el("th", {}, "item"), el("th", {}, "chance"), el("th", {}, "average quantity")),
        ...r.items.map((i) => el("tr", {}, el("td", { title: i.proto }, i.name || i.proto), el("td", {}, `${i.chance}%`), el("td", {}, String(i.average_qty))))),
      el("p", { class: "muted" }, `rarity: ${Object.entries(r.rarity).map(([k, v]) => `${k} ${v}`).join(", ")}`));
  };
  body.append(el("div", { class: "fields" }, el("label", {}, "table"), sel, el("label", {}, "rolls"), samples, el("label", {}, "seed"), seed),
    el("button", { class: "primary", onclick: run }, "Estimate"), out);
}
function gearInspector(body, d) {
  const who = el("input", { value: S.gearEntity || "", placeholder: "NPC id (n-…) or player name" });
  const out = el("div");
  const load = async () => {
    S.gearEntity = who.value.trim();
    if (!S.gearEntity) return;
    const r = await get("/api/gear/entity", { id: S.gearEntity });
    const change = (changes) => api("/api/gear/entity", { id: S.gearEntity, changes }).then(load);
    clear(out).append(el("h3", {}, `${r.name} `, el("span", { class: "muted" }, `${r.kind} ${r.id}`)),
      el("p", {}, `carrying ${r.encumbrance.weight}/${r.encumbrance.capacity} (${r.encumbrance.equipped} worn): ${r.encumbrance.state_name}`),
      el("table", {}, el("tr", {}, ...["slot", "item"].map((h) => el("th", {}, h))),
        ...r.layout.map((s) => el("tr", {}, el("td", {}, s.name), el("td", {}, s.items.map((id) => r.items.find((i) => i.id === id)?.name || id).join(", "))))),
      el("h3", {}, "Items"),
      el("table", {}, el("tr", {}, ...["item", "qty", "state", "condition", "value", ""].map((h) => el("th", {}, h))),
        ...r.items.map((i) => el("tr", { title: i.id }, el("td", {}, i.name), el("td", {}, String(i.qty)),
          el("td", {}, i.worn ? `${i.worn.join("+")}${i.active ? "" : ` (${i.inactive || "inactive"})`}` : i.reserved ? `crafting ${i.reserved}` : ""),
          el("td", {}, i.view && i.view.max_durability ? `${i.view.condition || ""} ${Math.round(i.view.durability)}/${Math.round(i.view.max_durability)}` : ""),
          el("td", {}, i.view ? String(i.view.value) : ""),
          el("td", {}, i.worn ? el("button", { onclick: () => change([{ op: "unequip", item: i.id }]) }, "unequip")
            : el("button", { onclick: () => change([{ op: "equip", item: i.id }]) }, "equip"),
            i.view && i.view.max_durability ? el("button", { onclick: () => change([{ op: "repair", item: i.id }]) }, "repair") : "",
            el("button", { onclick: () => confirm(`Destroy ${i.name}?`) && change([{ op: "destroy", item: i.id }]) }, "destroy"))))),
      el("h3", {}, "Sets"), el("ul", {}, ...Object.entries(r.sets || {}).map(([sid, s]) => el("li", {}, `${sid}: ${s.count}/${s.max} ${s.active ? `bonuses ${s.thresholds.join(", ")}` : "(inactive)"}${s.next ? `, next at ${s.next}` : ""}`))),
      el("h3", {}, "Equipment modifiers"), el("ul", {}, ...r.modifiers.map((m) => el("li", {}, `${m.stat} ${m.op} ${m.value} from ${m.source}`))),
      el("h3", {}, "Crafting"), el("ul", {}, ...r.jobs.map((j) => el("li", {}, `${j.name} ${j.progress}% `, el("button", { onclick: () => change([{ op: "cancel", job: j.id }]) }, "cancel")))));
    const proto = el("input", { placeholder: "item prototype" }), qty = el("input", { value: "1" });
    const loot = el("select", {}, ...gearOpts(gearDefsOf(d).loot_table, "(loot table)"));
    out.append(el("h3", {}, "Change"), el("div", { class: "row" }, proto, qty, el("button", { onclick: () => change([{ op: "give", proto: proto.value.trim(), qty: qty.value }]) }, "Give"),
      loot, el("button", { onclick: () => loot.value && change([{ op: "loot", table: loot.value }]) }, "Generate loot")),
      el("p", { class: "muted" }, "Every change is checked first and audited; changes apply to the live entity (not a draft)."));
  };
  body.append(el("div", { class: "row" }, who, el("button", { class: "primary", onclick: load }, "Inspect")), out);
  if (S.gearEntity) load();
}

// ---------------------------------------------------------------- drafts and publishing
async function viewDrafts() {
  const v = clear($("view"));
  const d = await get("/api/drafts");
  const t = el("table", {}, el("tr", {}, ...["draft", "editors", "updated", "status", "undo", ""].map((h) => el("th", {}, h))));
  for (const x of d.drafts) t.append(el("tr", {}, el("td", {}, x.key), el("td", {}, (x.editors || []).join(", ")), el("td", {}, (x.updated_at || "").slice(0, 16)),
    el("td", { class: x.stale ? "warn" : "" }, x.publishing ? "publishing…" : x.stale ? "live changed since" : "ok"), el("td", {}, String(x.history.undo.length)),
    el("td", {}, el("button", { onclick: () => reviewDraft(x.key) }, "Review"))));
  v.append(el("h2", {}, "Drafts"), t, d.preparing.length ? el("p", { class: "muted" }, `Preparing: ${d.preparing.join(", ")}`) : "",
    el("div", { class: "row" }, el("button", { onclick: () => reviewDraft("geography") }, "Geography draft / revisions")), el("div", { id: "review" }));
}
async function reviewDraft(key) {
  if (S.tab !== "drafts") return;
  const box = $("review") || $("view");
  clear(box).append(el("p", { class: "muted" }, "Loading the publication preview…"));
  let pv = null;
  try { pv = await get("/api/draft/preview", { area: key }); } catch (e) { pv = null; }
  const revs = await get("/api/revisions", { area: key });
  clear(box).append(el("h2", {}, `Review ${key}`));
  if (pv) {
    const val = pv.validation || {};
    box.append(el("p", { class: pv.stale ? "warn" : "muted" }, pv.stale ? "The live version changed since this draft began: publishing would overwrite those changes (publish with force after reviewing)." : "No live changes since the draft began."),
      pv.diff.pending ? el("p", { class: "muted" }, `Changes: ${pv.diff.message} — refreshing shortly`) :
        el("div", {}, el("h3", {}, `Changes (${pv.diff.total})`), el("pre", {}, (pv.diff.lines || []).join("\n") || "(no changes)")),
      el("h3", {}, "Validation"), val.pending ? el("p", { class: "muted" }, "validating in the background — review again in a moment") :
        el("div", {}, el("p", { class: val.ok ? "ok" : "error" }, val.ok ? "No errors." : `${(val.errors || []).length} error(s)`), el("pre", {}, [...(val.errors || []), ...(val.warnings || []).map((w) => "warning: " + w)].join("\n"))),
      pv.evacuated && pv.evacuated.length ? el("p", { class: "warn" }, `${pv.evacuated.length} occupant(s) of removed rooms will be moved to the start room.`) : "");
    const msg = el("input", { placeholder: "revision message" }), force = el("input", { type: "checkbox" });
    box.append(el("div", { class: "row" }, msg, el("label", {}, force, " force"),
      el("button", { class: "primary", disabled: pv.can_publish === false, onclick: async () => {
        const r = await api("/api/draft/publish", { area: key, message: msg.value, force: force.checked });
        toast(r.accepted ? r.message : `Published ${key} as revision ${r.revision}`); refreshBadge(); loadTree(); viewDrafts();
      } }, pv.can_publish === false ? "Publishing needs review" : "Publish"),
      el("button", { class: "danger", onclick: () => confirm(`Discard the draft of ${key}?`) && api("/api/draft/discard", { area: key }).then(() => { refreshBadge(); loadTree(); viewDrafts(); }) }, "Discard draft")));
    if (pv.diff.pending || (pv.validation && pv.validation.pending)) setTimeout(() => reviewDraft(key), 1500);
  } else box.append(el("p", { class: "muted" }, "No draft."));
  if (revs.rolling_back) { box.append(el("p", { class: "warn" }, "A rollback is running in the background…")); setTimeout(() => reviewDraft(key), 1500); }
  if (revs.rollback_error) box.append(el("p", { class: "error" }, `The last rollback failed: ${revs.rollback_error}`));
  box.append(el("h3", {}, "Revisions"), el("table", {}, ...revs.revisions.map((r) => el("tr", {}, el("td", {}, String(r.n)), el("td", {}, (r.at || "").slice(0, 16)), el("td", {}, r.by), el("td", {}, r.kind), el("td", {}, r.message || ""),
    el("td", {}, el("button", { onclick: async () => { let dd = await get("/api/revision/diff", { area: key, a: r.n });
        while (dd.accepted) { await new Promise((ok) => setTimeout(ok, 1000)); dd = await get("/api/revision/diff", { area: key, a: r.n }); }
        modal(el("h2", {}, `Revision ${r.n} → live`), el("pre", {}, dd.lines.join("\n") || "(same as live)")); } }, "diff"),
      el("button", { onclick: async () => { if (confirm(`Roll ${key} back to revision ${r.n}? (recorded as a new revision)`)) { const x = await api("/api/revision/rollback", { area: key, n: r.n }); if (!x.accepted) toast(`rolled back (revision ${x.revision})`); reviewDraft(key); } } }, "rollback"))))));
}

boot();

// ---------------------------------------------------------------- combat
async function viewCombat() {
  const v = clear($("view"));
  S.combatView = S.combatView || "definitions";
  const views = [["definitions", "Designer"], ["attack", "Attack preview"], ["space", "Trajectory & area"], ["simulator", "Simulator"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.combatView === id ? " active" : ""), onclick: () => { S.combatView = id; showTab("combat"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/combat/defs");
  S.combatDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Combat is not enabled (add the \"combat\" pack, or one of your own, to game.content_packs)."));
  ({ definitions: combatDefinitions, attack: combatAttack, space: combatSpace, simulator: combatSimulator, live: combatLive })[S.combatView](body, d);
}
function combatDefsOf(d) { return d.draft || d.live; }
function combatSummary(type, x) {
  switch (type) {
    case "combat_action": return [x.category, x.cost && `cost ${Object.entries(x.cost).map(([k, n]) => `${n} ${k}`).join(", ")}`, x.cooldown && `cooldown ${x.cooldown}s`].filter(Boolean).join(", ");
    case "range_band": return `${x.meters ?? "?"} m${x.melee ? ", melee" : ""}`;
    case "projectile_type": return `${x.behavior || "direct"}, speed ${x.speed ?? "?"}`;
    case "area_pattern": return `${x.shape || "single"}, ${x.rooms || 1} rooms`;
    case "combat_scenario": return `${(x.sides || []).map((sd) => sd.name).join(" vs ")}, ${x.battles || 100} battles`;
    case "death_policy": return x.outcome || "";
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function combatDefinitions(body, d) {
  const defs = combatDefsOf(d);
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("combat_policy", "default") }, "Policy…")));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "combat_policy") continue;
    const list = defs[type] || [];
    const det = el("details", {}, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, combatSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
}
function combatBuild(label, saved) {
  const stats = el("input", { value: saved.stats || "all=20", title: "statistics: all=20, strength=30, ..." });
  const weapon = el("input", { value: saved.weapon || "", placeholder: "weapon prototype (area:key)" });
  const armor = el("input", { value: saved.armor || "", placeholder: "armour prototypes, comma separated" });
  const ammo = el("input", { value: saved.ammo || "", placeholder: "ammunition prototype x count" });
  const read = () => {
    const st = {};
    for (const part of stats.value.split(",")) { const [k, n] = part.split("=").map((x) => x.trim()); if (k && n) st[k] = Number(n); }
    const out = { stats: st };
    if (weapon.value.trim()) out.weapon = weapon.value.trim();
    if (armor.value.trim()) out.armor = armor.value.split(",").map((x) => x.trim()).filter(Boolean);
    const m = ammo.value.trim().match(/^(\S+)(?:\s*x\s*(\d+))?$/);
    if (m) out.ammo = { proto: m[1], count: Number(m[2] || 20) };
    Object.assign(saved, { stats: stats.value, weapon: weapon.value, armor: armor.value, ammo: ammo.value });
    return out;
  };
  return { node: el("fieldset", {}, el("legend", {}, label), el("label", {}, "stats ", stats), el("label", {}, " weapon ", weapon),
    el("label", {}, " armour ", armor), el("label", {}, " ammo ", ammo)), read };
}
function combatAttack(body, d) {
  const defs = combatDefsOf(d);
  S.combatAtk = S.combatAtk || { a: {}, b: {} };
  const a = combatBuild("Attacker", S.combatAtk.a), b = combatBuild("Defender", S.combatAtk.b);
  const action = el("select", {}, ...(defs.combat_action || []).filter((x) => /attack/.test(x.category || "")).map((x) => el("option", { value: x.id }, x.name || x.id)));
  const defense = el("select", {}, ...["(stance)", "dodge", "block", "parry", "none"].map((x) => el("option", { value: x === "(stance)" ? "" : x }, x)));
  const rooms = el("input", { type: "number", value: 0, min: 0, max: 10, style: "width:4em" });
  const trials = el("input", { type: "number", value: 300, min: 1, max: 2000, style: "width:6em" });
  const out = el("div");
  const run = async () => {
    clear(out).append(el("p", { class: "muted" }, "running in the simulation sandbox…"));
    try {
      const r = (await api("/api/combat/preview/attack", { attacker: a.read(), defender: b.read(), action: action.value,
        defense: defense.value || undefined, rooms: Number(rooms.value), trials: Number(trials.value), draft: !!d.draft })).result;
      const pct = (x) => `${(100 * (x || 0)).toFixed(1)}%`;
      clear(out).append(
        el("p", {}, `${r.resolved}/${r.trials} resolved` + (r.timing ? ` · prep ${r.timing.prep}s, execute ${r.timing.exec}s, recover ${r.timing.recovery}s` : "") +
          ` · costs ${Object.entries(r.costs).map(([k, n]) => `${n} ${k}`).join(", ") || "none"}`),
        Object.keys(r.errors).length ? el("ul", {}, ...Object.entries(r.errors).map(([m, n]) => el("li", { class: "error" }, `${m} (${n}×)`))) : "",
        el("table", {}, ...Object.entries(r.rates).sort().map(([k, x]) => el("tr", {}, el("td", {}, k.replace(/_/g, " ")), el("td", {}, pct(x))))),
        el("p", {}, `damage: raw ${r.damage.avg_raw}, prevented ${r.damage.avg_prevented}, final ${r.damage.avg_final} (min ${r.damage.min}, max ${r.damage.max})`),
        el("table", {}, ...Object.entries(r.damage.distribution || {}).map(([k, n]) => el("tr", {}, el("td", {}, k), el("td", {}, String(n)),
          el("td", {}, el("div", { style: `background:#69c;height:.8em;width:${Math.round(300 * n / Math.max(1, r.resolved))}px` }))))),
        r.example ? el("details", {}, el("summary", {}, "One traced strike (value sources: controller, combatant, weapon, target, environment)"),
          el("pre", {}, JSON.stringify(r.example, null, 2))) : "");
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(a.node, b.node, el("div", { class: "row" }, "action ", action, " defense ", defense, " rooms apart ", rooms, " trials ", trials,
    el("button", { onclick: run }, "Preview")), out);
}
function combatSpace(body, d) {
  const defs = combatDefsOf(d);
  const room = el("input", { value: S.combatRoom || "", placeholder: "room id (area:key)" });
  const dir = el("input", { value: "north", style: "width:6em" });
  const arcing = el("input", { type: "checkbox" });
  const pat = el("select", {}, ...(defs.area_pattern || []).map((x) => el("option", { value: x.id }, x.name || x.id)));
  const out = el("div");
  const traj = async () => {
    S.combatRoom = room.value;
    try {
      const r = await api("/api/combat/preview/trajectory", { room: room.value.trim(), direction: dir.value.trim(), arcing: arcing.checked });
      clear(out).append(el("h3", {}, `From ${r.from} toward ${r.direction}`), r.steps.length ? el("table", {},
        el("tr", {}, ...["room", "exit", "metres", "sight", "effect", "blocked by"].map((h) => el("th", {}, h))),
        ...r.steps.map((x) => el("tr", {}, el("td", {}, `${x.name} `, el("span", { class: "muted" }, x.room)), el("td", {}, x.exit),
          el("td", {}, String(x.meters)), el("td", {}, x.sight ? "yes" : "no"), el("td", {}, x.effect ? "yes" : "no"), el("td", {}, x.blocked_by || "")))) :
        el("p", {}, "Nothing that way."));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  const area = async () => {
    S.combatRoom = room.value;
    try {
      const r = await api("/api/combat/preview/area", { room: room.value.trim(), pattern: pat.value, direction: dir.value.trim() });
      clear(out).append(el("h3", {}, `${pat.value} from ${r.center}`), el("ul", {}, ...r.rooms.map((x) => el("li", {}, `${x.name} (${x.room}), depth ${x.depth}`))),
        r.excluded_safe ? el("p", { class: "muted" }, "Fewer rooms than the pattern allows (safe rooms, closed doors or the area limit).") : "");
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(el("div", { class: "row" }, room, " direction ", dir, el("label", {}, " arcing ", arcing), el("button", { onclick: traj }, "Trajectory")),
    el("div", { class: "row" }, "pattern ", pat, el("button", { onclick: area }, "Area")), out);
}
function combatReport(r) {
  const pct = (x) => `${(100 * x).toFixed(1)}%`;
  return el("div", {},
    el("p", {}, `${r.scenario}: ${r.battles} battles in ${r.seconds} s (seed ${r.seed}) · draws ${r.draws} · average ${r.avg_duration} s, 95th percentile ${r.duration_p95} s`),
    el("table", {}, el("tr", {}, ...["side", "wins", "95% CI", "damage/battle", "hit", "defended", "crits", "survival"].map((h) => el("th", {}, h))),
      ...Object.entries(r.sides).map(([name, sd]) => el("tr", {}, el("td", {}, name), el("td", {}, pct(sd.win_rate)), el("td", {}, `${pct(sd.win_ci[0])}–${pct(sd.win_ci[1])}`),
        el("td", {}, String(sd.avg_damage)), el("td", {}, pct(sd.hit_rate)), el("td", {}, pct(sd.defense_rate)), el("td", {}, pct(sd.crit_rate)), el("td", {}, pct(sd.survival_rate))))),
    (r.flags || []).length ? el("ul", {}, ...r.flags.map((f) => el("li", { class: "warn" }, f))) : "",
    el("button", { onclick: () => { const a = el("a", { href: URL.createObjectURL(new Blob([JSON.stringify(r, null, 2)], { type: "application/json" })), download: `${r.scenario}-report.json` }); a.click(); } }, "Export report"));
}
function combatSimulator(body, d) {
  const defs = combatDefsOf(d);
  const sc = el("select", {}, ...(defs.combat_scenario || []).map((x) => el("option", { value: x.id }, x.name || x.id)));
  const battles = el("input", { type: "number", value: 200, min: 1, max: 100000, style: "width:7em" });
  const seed = el("input", { placeholder: "seed (scenario default)", style: "width:10em" });
  const out = el("div");
  const run = async () => {
    clear(out).append(el("p", { class: "muted" }, "simulating in a separate process…"));
    try {
      const res = await api("/api/combat/simulate", { scenario: sc.value, battles: Number(battles.value), seed: seed.value ? Number(seed.value) : undefined, draft: !!d.draft });
      if (res.job) {
        const poll = async () => {
          const j = await get(`/api/combat/job?${q({ id: res.job })}`);
          if (j.state === "running") { clear(out).append(el("p", { class: "muted" }, `job ${j.id} running…`)); setTimeout(poll, 1500); return; }
          clear(out).append(j.error ? el("p", { class: "error" }, j.error) : combatReport(j.result));
        };
        poll();
      } else clear(out).append(combatReport(res.result));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  const idx = el("input", { type: "number", value: 0, min: 0, style: "width:5em" });
  const replay = async () => {
    try {
      const r = (await api("/api/combat/replay", { scenario: sc.value, seed: Number(seed.value || (defs.combat_scenario.find((x) => x.id === sc.value) || {}).seed || 1), index: Number(idx.value) })).result;
      clear(out).append(el("p", {}, `winner ${r.winner ?? "none"} after ${r.duration} s · health ${JSON.stringify(r.health)}`),
        el("pre", {}, (r.entries || []).map((e) => `${e.t}s ${e.action} ${e.combatant}→${e.target}: ${e.contact}${e.final != null ? ` ${e.final}` : ""}`).join("\n")));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(el("div", { class: "row" }, sc, " battles ", battles, " ", seed, el("button", { onclick: run }, "Simulate")),
    el("div", { class: "row" }, "replay battle # ", idx, el("button", { onclick: replay }, "Replay")), out);
}
async function combatLive(body) {
  let r;
  try { r = await get("/api/combat/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  const s = r.summary;
  body.append(el("p", {}, `${s.engagements} engagements, ${s.fighters} fighters, ${s.projectiles} projectiles in flight, ${s.timeline} scheduled`),
    el("table", {}, el("tr", {}, ...["engagement", "mode", "members", "log", ""].map((h) => el("th", {}, h))),
      ...r.engagements.map((e) => el("tr", {}, el("td", {}, e.id), el("td", {}, e.mode), el("td", {}, e.members.map((m) => `${m.name} (${m.health ?? "?"})`).join(", ")),
        el("td", {}, String(e.entries)),
        el("td", {}, el("button", { onclick: async () => { await api("/api/combat/peace", { engagement: e.id }); showTab("combat"); } }, "End"),
          el("button", { onclick: async () => { const l = await get(`/api/combat/log?${q({ engagement: e.id })}`);
            const a = el("a", { href: URL.createObjectURL(new Blob([l.lines.map((x) => JSON.stringify(x)).join("\n")], { type: "application/x-ndjson" })), download: `${e.id}.jsonl` }); a.click(); } }, "Log"))))));
}

// ---------------------------------------------------------------- vehicles and mounts
async function viewVehicles() {
  const v = clear($("view"));
  S.vehView = S.vehView || "definitions";
  const views = [["definitions", "Designer"], ["preview", "Vehicle preview"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.vehView === id ? " active" : ""), onclick: () => { S.vehView = id; showTab("vehicles"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/vehicles/defs");
  S.vehDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Vehicles are not enabled (add the \"vehicles\" pack, or one of your own, to game.content_packs)."));
  ({ definitions: vehDefinitions, preview: vehPreview, live: vehLive })[S.vehView](body, d);
}
function vehSummary(type, x) {
  switch (type) {
    case "vehicle_category": return [x.nature, x.scale && `scale ${x.scale}`, x.controller && `controller ${x.controller}`].filter(Boolean).join(", ");
    case "vehicle_scale": return `rank ${x.rank ?? 0}, size ${x.size ?? "?"}${x.room_size ? `, needs ${x.room_size} rooms` : ""}`;
    case "movement_mode": return [x.medium, x.indoors ? "indoors" : "", (x.terrains || []).length ? `${x.terrains.length} terrains` : "any terrain"].filter(Boolean).join(", ");
    case "movement_profile": return Object.keys(x.modes || {}).join(", ");
    case "crew_role": return (x.capabilities || []).join(" ");
    case "vehicle_interior": return `${Object.keys(x.rooms || {}).length} rooms${Object.keys(x.bays || {}).length ? `, ${Object.keys(x.bays).length} bays` : ""}`;
    case "power_system": return [x.resource, (x.channels || []).join("/")].filter(Boolean).join(", ");
    case "vehicle_state": return (x.restricts || []).length ? `restricts ${x.restricts.join(", ")}` : "";
    case "control_policy": return [x.description ? String(x.description).slice(0, 40) : "",
      (x.mounted_combat || x.mounted_modes) && `mounted: ${x.mounted_combat || (x.mounted_modes || [])[0]}${(x.mounted_modes || []).length ? ` (${x.mounted_modes.join("/")})` : ""}`,
      x.rider_weapons === false && "riders fight through the mount"].filter(Boolean).join(", ");
    case "vehicle_blueprint": return `${x.chassis || "?"}, ${(x.stages || []).length} stages`;
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function vehDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("vehicle_policy", "default") }, "Policy…")));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "vehicle_policy") continue;
    const list = defs[type] || [];
    const det = el("details", {}, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, vehSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("h3", {}, "Prototypes"), el("p", { class: "muted" }, "Mounts, vehicles, mechs, ships and drones are prototypes with a \"vehicle\" field (edit them in Objects / NPCs); components are items with gear \"vehicle\" data."),
    el("table", {}, el("tr", {}, ...["prototype", "name", "kind", "category", "layout", ""].map((h) => el("th", {}, h))),
      ...d.prototypes.map((p) => el("tr", {}, el("td", {}, p.id), el("td", {}, p.name), el("td", {}, p.kind), el("td", {}, p.category || "-"), el("td", {}, p.layout || "-"),
        el("td", {}, el("button", { onclick: () => { S.vehPreviewProto = p.id; S.vehView = "preview"; showTab("vehicles"); } }, "Preview"))))));
}
function vehPreview(body, d) {
  S.vehComps = S.vehComps || {};
  const protoSel = el("select", {}, ...d.prototypes.map((p) => el("option", { value: p.id, selected: p.id === S.vehPreviewProto }, `${p.name} (${p.id})`)));
  const comps = el("textarea", { rows: 4, cols: 60, placeholder: "slot = item prototype, one per line (mech_right_arm = motorpool:autocannon)" }, S.vehComps[protoSel.value] || "");
  const pilot = el("input", { value: S.vehPilot || "reflexes=40", title: "a would-be pilot's statistics: reflexes=40, perception=30" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    const components = {};
    for (const line of comps.value.split("\n")) { const [k, v] = line.split("=").map((x) => x && x.trim()); if (k && v) components[k] = v; }
    const controller = {};
    for (const part of pilot.value.split(",")) { const [k, n] = part.split("=").map((x) => x.trim()); if (k && n) controller[k] = Number(n); }
    S.vehComps[protoSel.value] = comps.value; S.vehPilot = pilot.value; S.vehPreviewProto = protoSel.value;
    clear(out);
    let r;
    try { r = await api("/api/vehicles/preview", { prototype: protoSel.value, components, controller, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    vehRenderPreview(out, r);
  };
  body.append(el("div", { class: "row" }, el("label", {}, "vehicle ", protoSel), el("label", {}, " pilot ", pilot), el("label", {}, " draft definitions ", useDraft)),
    el("div", {}, comps), el("div", { class: "toolbar" }, el("button", { onclick: run }, "Preview")),
    el("p", { class: "muted" }, "Computed from prototypes and definitions only: nothing is spawned. Components: " +
      d.components.map((c) => `${c.id} [${c.slots.join("/")}]`).join(", ")), out);
  protoSel.onchange = () => { comps.value = S.vehComps[protoSel.value] || ""; run(); };
  if (d.prototypes.length) run();
}
function vehTable(rows, head) {
  return el("table", {}, head ? el("tr", {}, ...head.map((h) => el("th", {}, h))) : "", ...rows.map((r) => el("tr", {}, ...r.map((c) => el("td", {}, c == null ? "-" : String(c))))));
}
function vehRenderPreview(out, r) {
  if (r.problems && r.problems.length) out.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  out.append(el("h3", {}, `${r.name} · ${r.category || "?"} · ${r.nature} · scale ${r.scale} (rank ${r.scale_rank})`));
  out.append(el("h4", {}, "Effective statistics"), vehTable(Object.entries(r.statistics || {}).map(([k, s]) => [s.name || k, s.base, s.effective, s.effective !== s.base ? `${s.effective > s.base ? "+" : ""}${(s.effective - s.base).toFixed(1)}` : ""]), ["statistic", "base", "effective", "components"]));
  out.append(el("h4", {}, "Resources"), vehTable(Object.entries(r.resources || {}).map(([k, n]) => [k, n])));
  const e = r.engineering || {};
  out.append(el("h4", {}, "Power, mass, heat, cargo"), vehTable([["mass", e.mass], ["power output", e.power], ["power draw", `${e.total_draw} (${Object.entries(e.draw || {}).map(([c, n]) => `${c} ${n}`).join(", ")})`],
    ["heat / cooling", `${e.heat} / ${e.cooling}`], ["cargo capacity", e.cargo_capacity], ["thrust", e.thrust], ["shield", e.shield], ["armour protection", e.protection]]));
  if (r.power) out.append(el("p", {}, `Power system ${r.power.system}: ${r.power.resource || "-"}; channels ${Object.entries(r.power.allocation || {}).map(([c, n]) => `${c} ${n}%`).join(", ")}`));
  out.append(el("h4", {}, "Movement"), vehTable(Object.entries(r.movement || {}).map(([k, m]) => [`${m.name || k}${m.default ? " (default)" : ""}`, m.medium, `${m.seconds_per_room}s / room`,
    Object.entries(m.cost_per_room || {}).map(([res, n]) => `${n} ${res}`).join(", "), m.terrains.length ? m.terrains.join(" ") : "any", m.denied.join(" "), m.indoors ? "yes" : "no"]),
    ["mode", "medium", "full throttle", "cost", "terrains", "denied", "indoors"]));
  const a = r.armor || {};
  out.append(el("h4", {}, "Armour and damage"), el("p", {}, `${a.vital} ${a.vital_max ?? "-"}, structural durability ${a.structural_durability ?? "-"}, protection ${a.protection}, shield ${a.shield}; ` +
    `a person-scale weapon does ×${a.personal_weapon_factor} damage (scale policy)`),
    vehTable(Object.entries(a.parts || {}).map(([part, fx]) => [part, fx.map((x) => `below ${x.below}%: ${[x.disable && `disables ${x.disable.join(",")}`, x.weapons && `weapons ${x.weapons.join(",")}`, x.mobility != null && `mobility ×${x.mobility}`, x.state && `state ${x.state}`, x.leak && `leaks ${Object.keys(x.leak).join(",")}`].filter(Boolean).join(" ")}`).join("; ")]), ["part", "effects"]));
  out.append(el("h4", {}, "Positions"), vehTable(Object.entries(r.positions || {}).map(([k, p]) => [p.name, p.role, p.seats, p.controls ? "controls" : "", (p.capabilities || []).join(" "), p.protection ?? "-", p.room || "", (p.weapons || []).join(",")]),
    ["position", "role", "seats", "", "capabilities", "protection", "station", "weapons"]));
  out.append(el("h4", {}, "Installed and free"), vehTable((r.components || []).map((c) => [c.slot, c.name || c.item, c.kind])),
    el("p", { class: "muted" }, `free: ${Object.entries(r.free_slots || {}).map(([k, n]) => `${k}×${n}`).join(", ") || "none"}`));
  out.append(el("h4", {}, "Weapon compatibility"), vehTable(Object.entries(r.weapons || {}).map(([id, w]) => [w.name || id, w.size, w.draw, w.fits.join(", ") || "doesn't fit", w.free.join(", ")]),
    ["weapon", "size", "draw", "fits", "free now"]));
  if (r.control) out.append(el("h4", {}, "What combat reads (control policy)"), vehTable(Object.entries(r.control).map(([k, c]) => [k, c.from_vehicle, c.from_controller, c.total]),
    ["combat statistic", "from the vehicle", "from the pilot", "total"]));
  if (r.interior) out.append(el("p", {}, `Interior: ${r.interior.rooms.join(", ")}${Object.keys(r.interior.bays).length ? `; bays ${Object.entries(r.interior.bays).map(([k, b]) => `${k} (${b.capacity})`).join(", ")}` : ""}`));
}
async function vehLive(body) {
  let r;
  try { r = await get("/api/vehicles/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", {}, Object.entries(r.summary || {}).map(([k, n]) => `${k} ${n}`).join(" · ")),
    el("table", {}, el("tr", {}, ...["vehicle", "where", "owner", "state", "aboard", ""].map((h) => el("th", {}, h))),
      ...r.vehicles.map((v) => el("tr", {}, el("td", {}, `${v.name} `, el("span", { class: "muted" }, v.id)), el("td", {}, v.room || "-"), el("td", {}, v.owner),
        el("td", {}, `${v.state}${v.moving ? ", moving" : ""}${v.parked ? ", parked" : ""} (${v.mode})`),
        el("td", {}, Object.entries(v.aboard).map(([p, l]) => `${p}: ${l.join(", ")}`).join("; ") +
          (v.mounted ? ` — ${v.mounted.rider} rides ${v.mounted.mode}: ${v.mounted.fighting === "rider" ? "fights in person" : "the mount fights"}` : "")),
        el("td", {}, el("button", { onclick: async () => { await api("/api/vehicles/restore", { id: v.id }); showTab("vehicles"); } }, "Restore"))))));
}

// ---------------------------------------------------------------- economy
// Definitions are global records (drafts, revisions, publish, rollback as
// everywhere); money itself (balances, transactions, escrow) is never a
// record, so no draft or rollback can touch what anyone has.
async function viewEconomy() {
  const v = clear($("view"));
  S.ecoView = S.ecoView || "definitions";
  const views = [["definitions", "Designer"], ["preview", "Price preview"], ["shops", "Shops"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.ecoView === id ? " active" : ""), onclick: () => { S.ecoView = id; showTab("economy"); } }, label))));
  const body = el("div"); v.append(body);
  if (S.ecoView === "shops") return ecoShops(body);
  const d = await get("/api/economy/defs");
  ({ definitions: ecoDefinitions, preview: ecoPreview, live: ecoLive })[S.ecoView](body, d);
}
function ecoSummary(type, x) {
  switch (type) {
    case "currency": return [x.representation, (x.denominations || []).map((dn) => dn.name).join(" / ") || (x.decimals ? `${x.decimals} decimals` : ""), x.value && x.value !== "1" ? `worth ${x.value}` : ""].filter(Boolean).join(", ");
    case "bank": return [(x.rooms || []).join(" ") || (x.remote ? "remote" : ""), x.interest && `${x.interest}%/yr`, (x.currencies || []).join(" ")].filter(Boolean).join(", ");
    case "economic_region": return [x.scale, x.parent && `in ${x.parent}`, x.currency, (x.taxes || []).length ? `taxes ${x.taxes.join(" ")}` : ""].filter(Boolean).join(", ");
    case "tax_policy": return [x.kind, x.rate && `${x.rate}%`, x.inclusive ? "included" : "", x.treasury ? `-> ${x.treasury}` : (x.destroy ? "destroyed" : "")].filter(Boolean).join(", ");
    case "marketplace": return [x.scope, (x.currencies || []).join(" "), x.commission && `commission ${x.commission}%`].filter(Boolean).join(", ");
    case "production_facility": return [x.room, (x.recipes || []).join(" ") || (x.blueprint && `blueprint ${x.blueprint}`), x.every && `every ${x.every}s`].filter(Boolean).join(", ");
    case "warehouse": return [(x.rooms || []).join(" "), x.fee ? `${x.fee}/unit/day` : "free"].join(", ");
    case "trade_route": return `${x.from} -> ${x.to}: ${(x.goods || []).join(" ")}${x.method ? ` by ${x.method}` : ""}`;
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function ecoDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    " · balances and transactions are never part of a draft" + (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("economy_policy", "default") }, "Economy policy…")));
  const lists = { currency: defs.currencies };
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "economy_policy") continue;
    const list = lists[type] || defs[type] || [];
    const det = el("details", { open: type === "currency" }, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, ecoSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || (x.implicit ? "implicit" : "?"))),
      el("td", {}, d.can_edit && !x.implicit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("h3", {}, "Merchants (shops)"), el("p", { class: "muted" }, "Shops are records of their area: edit them with the area (Records). Stock, money and prices live in the ledger and the shop's state."),
    el("table", {}, el("tr", {}, ...["shop", "name", "room / keeper", "currency", "items", "pricing", "services"].map((h) => el("th", {}, h))),
      ...d.shops.map((sh) => el("tr", {}, el("td", {}, sh.key), el("td", {}, sh.name), el("td", {}, sh.room || sh.keeper || "-"), el("td", {}, sh.currency || "default"),
        el("td", {}, String(sh.sells)), el("td", {}, sh.pricing), el("td", { class: "muted" }, [sh.instances && "instances", sh.consignment && `consignment ${sh.consignment}%`, sh.orders && "orders"].filter(Boolean).join(", "))))));
}
async function ecoPreview(body, d) {
  const shopSel = el("select", {}, ...d.shops.map((sh) => el("option", { value: sh.key }, `${sh.name} (${sh.key})`)));
  const proto = el("input", { placeholder: "item prototype, e.g. market:loaf" });
  const qty = el("input", { type: "number", value: "1", min: "1", max: "100", style: "width:5em" });
  const curSel = el("select", {}, ...(d.draft || d.live).currencies.map((c) => el("option", { value: c.id }, c.id)));
  const amounts = el("input", { value: "1 10 100 325 10000", placeholder: "amounts in smallest units" });
  const text = el("input", { placeholder: "parse, e.g. 3g2s" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    clear(out);
    let r;
    try { r = await api("/api/economy/preview", { shop: shopSel.value, prototype: proto.value.trim(), qty: Number(qty.value), currency: curSel.value,
      amounts: amounts.value.split(/\s+/).filter(Boolean).map(Number), text: text.value || undefined, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    if (r.quote) {
      const q = r.quote;
      const line = (label, x) => el("tr", {}, el("td", {}, label), el("td", {}, String(x.unit)), el("td", {}, x.text),
        el("td", { class: "muted" }, [...x.notes, ...x.taxes.map((t) => `${t.name || t.id} ${t.amount}${t.inclusive ? " incl." : ""}`)].join(", ")));
      out.append(el("h3", {}, `${q.shop} (${q.currency}${q.region ? `, region ${q.region}` : ""})`),
        el("p", { class: "muted" }, `region factor ${q.region_factor.toFixed(3)} · dynamic factor ${q.dynamic_factor.toFixed(3)}`),
        el("table", {}, el("tr", {}, ...["", "unit", "total", "notes and taxes"].map((h) => el("th", {}, h))), line("customer buys", q.buy), line("customer sells", q.sell)));
    }
    if (r.currency) {
      out.append(el("h3", {}, `${r.currency.plural}`), el("table", {}, ...Object.entries(r.currency.formatted).map(([n, t]) => el("tr", {}, el("td", {}, n), el("td", {}, t)))));
      if (r.currency.parsed != null) out.append(el("p", {}, `"${text.value}" = ${r.currency.parsed}`));
    }
  };
  body.append(el("p", { class: "muted" }, "Prices and amounts as the live (or draft) definitions make them. Nothing is bought, spawned or saved."),
    el("div", { class: "toolbar" }, shopSel, proto, "qty", qty, el("label", {}, useDraft, " draft"), el("button", { onclick: run }, "Quote")),
    el("div", { class: "toolbar" }, curSel, amounts, text, el("button", { onclick: run }, "Format")), out);
}
async function ecoLive(body) {
  let r;
  try { r = await get("/api/economy/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("h3", {}, "Money supply"), el("table", {}, el("tr", {}, ...["currency", "issued", "destroyed", "circulating", "in coins", "stored", "reserved", "transactions"].map((h) => el("th", {}, h))),
    ...Object.entries(r.supply).map(([c, s]) => el("tr", {}, el("td", {}, c), ...[s.issued, s.destroyed, s.text, s.physical, s.stored, s.reserved, s.transactions].map((x) => el("td", {}, String(x)))))));
  body.append(el("p", {}, Object.entries(r.counts).map(([k, n]) => `${k.replace(/_/g, " ")}: ${n}`).join(" · ")));
  if (r.problems.length) body.append(el("h3", {}, "Problems"), el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  else body.append(el("p", { class: "muted" }, "Ledger, coins and escrow agree."));
  body.append(el("h3", {}, "Treasuries"), el("table", {}, ...r.treasuries.map((t) => el("tr", {}, el("td", {}, t.id), el("td", {}, Object.values(t.balances).join(", ") || "empty")))));
  body.append(el("h3", {}, "Open listings"), el("table", {}, ...r.listings.map((l) => el("tr", {}, el("td", {}, l.id), el("td", {}, l.kind), el("td", {}, `${l.qty} x ${l.name}`), el("td", {}, l.seller_name), el("td", {}, l.market)))));
  body.append(el("h3", {}, "Businesses"), el("table", {}, ...r.businesses.map((b) => el("tr", {}, el("td", {}, b.name), el("td", {}, b.kind), el("td", {}, b.owners.join(", ")), el("td", {}, b.balance)))));
  body.append(el("h3", {}, "Production"), el("table", {}, ...r.facilities.map((f) => el("tr", {}, el("td", {}, f.name), el("td", {}, f.makes.join(" ")), el("td", {}, `${f.runs} runs, ${f.made} made`), el("td", { class: "muted" }, f.why || "")))));
  body.append(el("h3", {}, "Shipments"), el("table", {}, ...r.shipments.map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.state), el("td", {}, x.to), el("td", {}, x.where || "")))));
}

// ---------------------------------------------------------------- appearance
// Definitions are global records (drafts, revisions, publish, rollback as
// everywhere); a prototype's appearance is its "appearance" field (area
// drafts). The preview is text only: what players would read, from several
// points of view. Nothing is spawned, saved or drawn.
async function viewAppearance() {
  const v = clear($("view"));
  S.appView = S.appView || "definitions";
  const views = [["definitions", "Designer"], ["effects", "Equipment effects"], ["scene", "Scene"], ["prototypes", "NPCs, mounts, vehicles, items"], ["preview", "Preview"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.appView === id ? " active" : ""), onclick: () => { S.appView = id; showTab("appearance"); } }, label))));
  const body = el("div"); v.append(body);
  let d;
  try { d = await get("/api/appearance/defs"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  S.appDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Appearance is not enabled (add the \"appearance\" pack, or one of your own, to game.content_packs). Drafts can still be previewed."));
  ({ definitions: appDefinitions, effects: appEffects, scene: appScene, prototypes: appPrototypes, preview: appPreview })[S.appView](body, d);
}
// A scene (0.25.0): several characters, NPCs, companions, mounts (ridden or
// not), vehicles and mechs together, each with props, flags,
// transformations, own effects, a kit at chosen advancement levels and
// states; lit, dim or dark; seen by an observer with chosen flags and
// display mode; live or draft definitions.
function appSceneParseKV(text) {
  const out = {};
  String(text || "").split(/\s+/).filter(Boolean).forEach((w) => {
    const i = w.indexOf("=");
    if (i > 0) { const k = w.slice(0, i); const v = w.slice(i + 1); out[k] = v !== "" && !isNaN(Number(v)) ? Number(v) : v; }
  });
  return out;
}
function appSceneKit(text) {
  return String(text || "").split(";").map((l) => l.trim()).filter(Boolean).map((l) => {
    const [proto, ...rest] = l.split(/\s+/);
    const enh = {}; const effects = [];
    rest.forEach((w) => { if (w.startsWith("+")) effects.push(w.slice(1)); else if (w.includes("=")) { const [k, v] = w.split("="); enh[k] = Number(v); } });
    return { proto, enh, effects };
  });
}
function appScene(body, d) {
  const people = d.prototypes.filter((p) => p.role !== "item");
  S.sceneRows = S.sceneRows || [
    { who: "character", name: "Aria", props: "", flags: "", tfs: "", states: "", rides: "", kit: "", effects: "", powered: false },
    { who: (people.find((p) => p.role === "mount") || {}).id || "", name: "", props: "evolution=2", flags: "", tfs: "", states: "moving", rides: "", kit: "", effects: "", powered: false }
  ];
  const rowsBox = el("div");
  const words = (t) => String(t || "").split(/[\s,]+/).filter(Boolean);
  const drawRows = () => {
    clear(rowsBox);
    S.sceneRows.forEach((r, i) => {
      const who = el("select", { onchange: (e) => { r.who = e.target.value; } }, el("option", { value: "character", selected: r.who === "character" }, "a player character"),
        ...people.map((p) => el("option", { value: p.id, selected: p.id === r.who }, `${p.name} (${p.role}, ${p.id})`)));
      const inp = (key, ph, size) => el("input", { value: r[key] || "", placeholder: ph, size: size || 14, oninput: (e) => { r[key] = e.target.value; } });
      const rides = el("select", { onchange: (e) => { r.rides = e.target.value; } }, el("option", { value: "" }, "on foot"),
        ...S.sceneRows.map((_, j) => j === i ? null : el("option", { value: String(j), selected: String(j) === String(r.rides) }, `riding #${j + 1}`)).filter(Boolean));
      const powered = el("input", { type: "checkbox", checked: !!r.powered, onchange: (e) => { r.powered = e.target.checked; } });
      rowsBox.append(el("div", { class: "row" }, el("b", {}, `#${i + 1} `), who, inp("name", "name"), inp("props", "props: stage=shadow bond=60", 22),
        inp("flags", "flags"), inp("tfs", "transformations"), inp("effects", "own effects"), inp("states", "states: moving running"),
        rides, el("label", {}, " powered ", powered),
        el("button", { onclick: () => { S.sceneRows.splice(i, 1); drawRows(); } }, "remove")),
      el("div", { class: "row" }, inp("kit", "kit: armory:steel_sword refinement=15 ascension=1; armory:mail_hauberk", 70)));
    });
  };
  drawRows();
  const light = el("select", {}, ...["lit", "dim", "dark"].map((l) => el("option", { value: l, selected: l === (S.sceneLight || "lit") }, l)));
  const obsFlags = el("input", { value: S.sceneObs || "", placeholder: "observer flags: sense_magic spirit_sight", size: 30 });
  const mode = el("select", {}, ...["full", "simple", "color", "text", "off"].map((m) => el("option", { value: m, selected: m === (S.sceneMode || "full") }, m)));
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    S.sceneLight = light.value; S.sceneObs = obsFlags.value; S.sceneMode = mode.value;
    clear(out);
    const entities = S.sceneRows.map((r) => {
      const e = r.who === "character" ? { character: true } : { prototype: r.who };
      if (r.name) e.name = r.name;
      const props = appSceneParseKV(r.props); if (Object.keys(props).length) e.props = props;
      if (words(r.flags).length) e.flags = words(r.flags);
      if (words(r.tfs).length) e.transformations = words(r.tfs);
      if (words(r.effects).length) e.effects = words(r.effects);
      if (words(r.states).length) e.states = words(r.states);
      if (r.rides !== "" && r.rides != null) e.rides = Number(r.rides);
      if (r.powered) e.powered = true;
      const kit = appSceneKit(r.kit); if (kit.length) e.wearing = kit;
      e.equipped = true;
      return e;
    });
    let r;
    try { r = await api("/api/appearance/scene_preview", { entities, light: light.value, observer: { flags: words(obsFlags.value), mode: mode.value }, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    out.append(el("h4", {}, `In the room (${r.light})`), el("pre", { class: "preview" }, r.listing.join("\n")));
    r.entities.forEach((x, i) => {
      out.append(el("h4", {}, `#${i + 1} ${x.name}`), el("p", { class: "muted" }, `roles: ${x.roles.join(", ")} · states: ${x.states.join(", ")}`),
        el("pre", { class: "preview" }, x.look));
      if (x.own.length) out.append(el("table", {}, el("tr", {}, ...["own effect", "from", "on", "intensity", "text"].map((h) => el("th", {}, h))),
        ...x.own.map((a) => el("tr", {}, el("td", {}, a.name), el("td", { class: "muted" }, a.sources.join(", ")),
          el("td", {}, a.part ? `${a.part}${a.part_state !== "ok" ? ` (${a.part_state})` : ""}` : ""), el("td", {}, String(a.intensity || 1)), el("td", {}, a.text || "")))));
      if (x.items.length) out.append(el("p", {}, `Equipment: ${x.items.map((a) => `${a.item}: ${a.name}`).join("; ")}`));
      if (Object.keys(x.scores).length) out.append(el("p", { class: "muted" }, `Scores: ${Object.entries(x.scores).map(([k, s]) => `${k} ${s.points}`).join(", ")}`));
      if (x.movement) out.append(el("p", {}, `Moving: ${x.movement}`));
      if (x.actions.length) out.append(el("p", { class: "muted" }, `Action lines: ${x.actions.join(", ")}`));
      out.append(el("details", {}, el("summary", {}, "GMCP (what the observer perceives)"), el("pre", { class: "preview" }, JSON.stringify(x.gmcp, null, 2))));
    });
  };
  body.append(el("p", { class: "muted" }, "Several entities together, as an observer would read them. Throwaway objects only: nothing is spawned, saved or announced."),
    rowsBox, el("div", { class: "row" }, el("button", { onclick: () => { S.sceneRows.push({ who: "character", name: "", props: "", flags: "", tfs: "", states: "", rides: "", kit: "", effects: "", powered: false }); drawRows(); } }, "+ entity"),
      el("label", {}, " light ", light), el("label", {}, " observer ", obsFlags), el("label", {}, " mode ", mode), el("label", {}, " draft ", useDraft),
      el("button", { class: "primary", onclick: run }, "Preview")), out);
  if (S.sceneAuto) run();
}
// Equipment appearance effects (docs/EFFECTS.md): categories, effects and
// scores as records (drafts, publishing, rollback as for every record),
// a previewer for one effect in every display mode, and a fully equipped
// preview (items at chosen advancement levels) from an observer's view.
const FX_KINDS = [["effect_category", "Categories"], ["appearance_effect", "Effects"], ["appearance_score", "Appearance scores"]];
function fxSummary(type, x) {
  const cond = (c) => c ? Object.keys(c).join(" ") : "";
  switch (type) {
    case "effect_category": return [x.visibility, x.short].filter(Boolean).join(", ");
    case "appearance_effect": return [x.category, x.scope === "wearer" || x.scope === "entity" ? "entity" : "", x.auto ? "automatic" : "", (x.applies || []).join(" "),
      (x.entities || []).length ? `for ${x.entities.join(" ")}` : "", (x.attach || []).length ? `on ${x.attach.join("/")}` : "",
      (x.states || []).length ? `while ${x.states.join("/")}` : "", x.intensity_from ? `intensity by ${x.intensity_from.from}` : "", x.move ? "trail" : "",
      x.when && `when ${cond(x.when)}`, x.group && `group ${x.group}`, x.priority != null && `priority ${x.priority}`, x.visibility,
      x.duration ? `${x.duration}s` : "", x.customize ? "customizable" : "", x.unlock ? "unlockable" : ""].filter(Boolean).join(", ");
    case "appearance_score": return [(x.applies || []).join(" "), (x.entities || []).length ? `entities ${x.entities.join(" ")}` : "", Object.keys(x.points || {}).join(" "),
      `thresholds ${Object.entries(x.thresholds || {}).map(([k, v]) => `${k}: ${[].concat(v).join(" ")}`).join("; ")}`].join(", ");
    default: return "";
  }
}
function appEffects(body, d) {
  const defs = d.draft || d.live;
  if (d.draft && d.draft.new_problems && d.draft.new_problems.length) body.append(el("ul", {}, ...d.draft.new_problems.map((p) => el("li", { class: "error" }, p))));
  body.append(el("p", { class: "muted" }, "Effects are cosmetic: they describe equipment and never change what it does. " +
    "Conditions read advancement, rarity, quality, sockets, sets, resonance, the environment and more; " +
    "visibility follows light, coverage and senses. Edits go to the draft; publish or roll back as usual."));
  for (const [type, label] of FX_KINDS) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "appearance_effect" }, el("summary", {}, `${label} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${label.toLowerCase().replace(/s$/, "")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, fxSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : ""),
      el("td", {}, type === "appearance_effect" ? el("button", { onclick: () => { S.fxEffect = x.id; fxPreviewOne(one, d); } }, "Preview") : "")))));
    body.append(det);
  }
  const one = el("div");
  const full = el("div");
  body.append(el("h3", {}, "One effect"), one, el("h3", {}, "Fully equipped"), full);
  fxPreviewOne(one, d);
  fxPreviewFull(full, d);
}
function fxPreviewOne(box, d) {
  clear(box);
  const defs = d.draft || d.live;
  const effects = defs.appearance_effect || [];
  const items = d.prototypes.filter((p) => p.role === "item");
  const effSel = el("select", {}, ...effects.map((x) => el("option", { value: x.id, selected: x.id === S.fxEffect }, x.name || x.id)));
  const itemSel = el("select", {}, el("option", { value: "" }, "(no item)"), ...items.map((p) => el("option", { value: p.id, selected: p.id === S.fxItem }, `${p.name} (${p.id})`)));
  const colors = el("input", { placeholder: "colours, e.g. azure gold", value: S.fxColors || "" });
  const style = el("input", { placeholder: "style", value: S.fxStyle || "", size: 10 });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    S.fxEffect = effSel.value; S.fxItem = itemSel.value; S.fxColors = colors.value; S.fxStyle = style.value;
    clear(out);
    if (!effSel.value) return;
    let r;
    try {
      r = await api("/api/appearance/effect_preview", { effect: effSel.value, item: itemSel.value || undefined,
        colors: colors.value.trim() ? colors.value.trim().split(/[\s,]+/) : undefined, style: style.value.trim() || undefined, draft: useDraft.checked }, { quiet: true });
    } catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const modes = Object.keys(r.texts);
    const keys = [...new Set(modes.flatMap((m) => Object.keys(r.texts[m])))];
    out.append(el("p", { class: "muted" }, `seen: ${r.visibility} · colours: ${(r.colors || []).join(", ") || "none"}`),
      el("table", {}, el("tr", {}, el("th", {}, ""), ...modes.map((m) => el("th", {}, m))),
        ...keys.map((k) => el("tr", {}, el("td", {}, k), ...modes.map((m) => el("td", {}, r.texts[m][k] || ""))))));
    if (r.on_item) out.append(el("p", {}, r.on_item.active ? "Showing on this item." : `Not showing on this item: ${r.on_item.why.join("; ")}.`));
    if (r.problems && r.problems.length) out.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  };
  [effSel, itemSel].forEach((s) => { s.onchange = run; });
  box.append(el("div", { class: "row" }, el("label", {}, "effect ", effSel), el("label", {}, " on ", itemSel), colors, style,
    el("label", {}, " draft ", useDraft), el("button", { class: "primary", onclick: run }, "Preview")), out);
  if (effects.length) run();
}
function fxPreviewFull(box, d) {
  const people = d.prototypes.filter((p) => p.role !== "item");
  const items = d.prototypes.filter((p) => p.role === "item");
  const who = el("select", {}, ...people.map((p) => el("option", { value: p.id, selected: p.id === S.fxWho }, `${p.name} (${p.role}, ${p.id})`)));
  const kit = el("textarea", { rows: 5, cols: 70, placeholder: `items worn, one a line: <prototype> [track=level ...] [+effect ...]\ne.g. ${items[0] ? items[0].id : "area:sword"} refinement=15 ascension=1` }, S.fxKit || "");
  const light = el("select", {}, ...["lit", "dim", "dark"].map((l) => el("option", { value: l, selected: l === (S.fxLight || "lit") }, l)));
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const parse = () => kit.value.split("\n").map((l) => l.trim()).filter(Boolean).map((l) => {
    const [proto, ...rest] = l.split(/\s+/);
    const enh = {}; const effects = [];
    rest.forEach((w) => { if (w.startsWith("+")) effects.push(w.slice(1)); else if (w.includes("=")) { const [k, v] = w.split("="); enh[k] = Number(v); } });
    return { proto, enh, effects };
  });
  const run = async () => {
    S.fxWho = who.value; S.fxKit = kit.value; S.fxLight = light.value;
    clear(out);
    let r;
    try { r = await api("/api/appearance/preview", { prototype: who.value, wearing: parse(), equipped: true, light: light.value, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const fx = r.effects;
    out.append(el("h4", {}, "look (a stranger)"), el("pre", { class: "preview" }, r.look));
    if (!fx) { out.append(el("p", { class: "muted" }, "Effects are off in this game.")); return; }
    if (fx.room) out.append(el("p", {}, `In the room: … is here, ${fx.room}.`));
    out.append(el("h4", {}, "By item"), el("table", {}, el("tr", {}, ...["item", "effects", "scores", "listed as"].map((h) => el("th", {}, h))),
      ...fx.items.map((i) => el("tr", {}, el("td", {}, i.name), el("td", {}, i.effects.map((e) => `${e.name} (${e.sources.join(", ")})`).join("; ") || "-"),
        el("td", { class: "muted" }, Object.entries(i.scores).map(([k, s]) => `${k} ${s.points}${s.thresholds.length ? ` ≥ ${s.thresholds.join(", ")}` : ""}`).join("; ")),
        el("td", {}, i.tag || "")))));
    if (fx.wearer.length) out.append(el("p", {}, `Around the wearer: ${fx.wearer.map((e) => e.name).join(", ")}`));
    out.append(el("h4", {}, "As each display mode shows it"), el("table", {}, ...Object.entries(fx.modes).map(([m, l]) => el("tr", {}, el("td", {}, m), el("td", {}, l.join(" ") || "(nothing)")))),
      el("h4", {}, "GMCP (what the observer perceives)"), el("pre", { class: "preview" }, JSON.stringify(fx.seen, null, 2)));
  };
  box.append(el("div", { class: "row" }, el("label", {}, "who ", who), el("label", {}, " light ", light), el("label", {}, " draft ", useDraft)),
    kit, el("div", {}, el("button", { class: "primary", onclick: run }, "Preview")), out);
  if (people.length && kit.value.trim()) run();
}
const APP_KINDS = [["appearance_attribute", "Attributes"], ["appearance_template", "Templates"], ["body_feature", "Anatomical features"],
  ["disguise_template", "Disguises"], ["appearance_transformation", "Transformations"], ["appearance_mod", "Modifications"],
  ["visible_condition", "Visible conditions"]];
function appSummary(type, x) {
  switch (type) {
    case "appearance_attribute": return [x.type, x.section, x.part && `on ${x.part}`, x.short_rank != null && `short #${x.short_rank}`, x.editable].filter(Boolean).join(", ");
    case "appearance_template": return [x.inherits && `inherits ${x.inherits}`, (x.applies || []).join(" "), x.noun && `noun ${x.noun}`, x.enclosure].filter(Boolean).join(", ");
    case "body_feature": return [x.kind, x.part && `on ${x.part}`, x.visible].filter(Boolean).join(", ");
    case "disguise_template": return [x.kind, x.identity ? "hides identity" : "", x.difficulty != null && `difficulty ${x.difficulty}`, (x.defeated_by || []).length ? `beaten by ${x.defeated_by.join(" ")}` : ""].filter(Boolean).join(", ");
    case "appearance_transformation": return [x.template && `as ${x.template}`, x.group && `group ${x.group} (${x.conflict || "replace"})`, x.recognition, x.permanent ? "permanent" : (x.duration ? `${x.duration}s` : "")].filter(Boolean).join(", ");
    case "appearance_mod": return [x.choose && `choose ${x.choose}`, x.add_mark && `adds ${x.add_mark.attribute}`, x.cost && `${x.cost.amount} ${x.cost.currency}`, x.permanent === false || x.duration ? `${x.duration}s` : "permanent", (x.sources || []).join(" ")].filter(Boolean).join(", ");
    case "visible_condition": return [x.source, (x.ids || []).join(" "), x.below != null && `below ${x.below}%`, x.group].filter(Boolean).join(", ");
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function appDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const pol = defs.policy || {};
  body.append(el("h3", {}, "Recognition policy"),
    el("p", {}, `recognition: ${pol.recognition} · NPC names: ${pol.npc_names} · who shows names: ${pol.who_names ? "yes" : "no"} · default template: ${pol.default_template || "-"} · ` +
      `descriptions: ${pol.description_mode} · dim below light ${pol.dim_light}`),
    d.can_edit ? el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("appearance_policy", "default") }, "Edit policy…")) : "");
  for (const [type, label] of APP_KINDS) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "appearance_template" }, el("summary", {}, `${label} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${label.toLowerCase().replace(/s$/, "")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, appSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  const t = defs.templates || {};
  body.append(el("h3", {}, "Templates as resolved (inheritance applied)"), el("table", {}, el("tr", {}, ...["template", "noun", "attributes", "features"].map((h) => el("th", {}, h))),
    ...Object.values(t).map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.noun || (x.noun_attribute ? `by ${x.noun_attribute}` : "-")),
      el("td", { class: "muted" }, Object.keys(x.attrs || {}).join(" ")), el("td", {}, Object.entries(x.features || {}).map(([p, f]) => `${p}: ${f}`).join(", "))))));
}
const APP_ROLES = [["npc", "NPCs"], ["mount", "Mounts"], ["vehicle", "Vehicles and mechs"], ["item", "Equipment: coverage and cosmetics"]];
const APP_EXAMPLE = {
  npc: { template: "human", known: false, attributes: { presentation: "man", height: 185, hair_color: "black" }, features: {}, mode: "hybrid", services: [] },
  mount: { template: "horse", attributes: { coat_color: "bay", size: "large" } },
  vehicle: { template: "vehicle", enclosure: "windowed", attributes: { chassis: "jeep", color_scheme: "olive-drab", paint_finish: "weathered" } },
  item: { worn: "a long grey coat", layer: 3, covers: ["arms", "back"], closable: true, closed_covers: ["chest", "waist"], transparency: 0, colors: ["grey"], material: "wool" }
};
function appPrototypes(body, d) {
  body.append(el("p", { class: "muted" }, "A prototype's appearance is its \"appearance\" field, saved to its area's draft (publish it with the area). " +
    `Keys: ${d.proto_keys.join(", ")}.`));
  for (const [role, label] of APP_ROLES) {
    const list = d.prototypes.filter((p) => p.role === role);
    const det = el("details", { open: role === "npc" }, el("summary", {}, `${label} (${list.length}, ${list.filter((p) => p.has_appearance).length} with an appearance)`));
    det.append(el("table", {}, ...list.map((p) => el("tr", {}, el("td", {}, p.id), el("td", {}, p.name), el("td", { class: "muted" }, p.has_appearance ? (p.template || "look set") : "none"),
      el("td", {}, d.can_edit_prototypes ? el("button", { onclick: () => appEditProto(p, role) }, "Edit appearance") : ""),
      el("td", {}, role === "item" ? "" : el("button", { onclick: () => { S.appPreviewProto = p.id; S.appView = "preview"; showTab("appearance"); } }, "Preview"))))));
    body.append(det);
  }
}
async function appEditProto(p, role) {
  const info = await get("/api/proto", { id: p.id });
  const box = clear($("inspector"));
  const current = (info.data && info.data.appearance) || null;
  const text = el("textarea", { rows: 16, cols: 60 }, JSON.stringify(current || APP_EXAMPLE[role], null, 2));
  const msg = el("p", { class: "muted" }, current ? "Edit the JSON; it is checked when saved." : "No appearance yet: an example to start from.");
  const save = async (value) => {
    try { await api("/api/proto/set", { id: p.id, field: "appearance", value, etag: info.etag }); toast("appearance saved to the draft"); refreshBadge(); appEditProto(p, role); }
    catch (e) { msg.textContent = e.message || String(e); msg.className = "error"; }
  };
  box.append(el("h2", {}, `${p.name}`), el("p", { class: "muted" }, `${p.id} · ${role}`), text, msg,
    el("div", { class: "row" }, el("button", { class: "primary", onclick: () => { try { JSON.parse(text.value); } catch (e) { msg.textContent = `not valid JSON: ${e.message}`; msg.className = "error"; return; } save(text.value); } }, "Save"),
      current ? el("button", { class: "danger", onclick: () => confirm("Remove this prototype's appearance?") && save("none") }, "Remove") : "",
      role === "item" ? "" : el("button", { onclick: () => { S.appPreviewProto = p.id; S.appUnsaved = text.value; S.appView = "preview"; showTab("appearance"); } }, "Preview these changes")));
}
function appPreview(body, d) {
  const defs = d.draft || d.live;
  const people = d.prototypes.filter((p) => p.role !== "item");
  const items = d.prototypes.filter((p) => p.role === "item");
  const protoSel = el("select", {}, ...people.map((p) => el("option", { value: p.id, selected: p.id === S.appPreviewProto }, `${p.name} (${p.id})`)));
  const unsaved = el("textarea", { rows: 6, cols: 60, placeholder: "unsaved appearance changes, merged over the prototype's: {\"attributes\": {\"hair_color\": \"red\"}}" }, S.appUnsaved || "");
  const wearing = el("select", { multiple: true, size: 6 }, ...items.map((p) => el("option", { value: p.id, selected: (S.appWearing || []).includes(p.id) }, `${p.name} (${p.id})`)));
  const disguises = el("select", { multiple: true, size: 4 }, ...(defs.disguise_template || []).map((x) => el("option", { value: x.id, selected: (S.appDisguises || []).includes(x.id) }, x.name || x.id)));
  const tfs = el("select", { multiple: true, size: 4 }, ...(defs.appearance_transformation || []).map((x) => el("option", { value: x.id, selected: (S.appTfs || []).includes(x.id) }, x.name || x.id)));
  const light = el("select", {}, ...["lit", "dim", "dark"].map((l) => el("option", { value: l, selected: l === (S.appLight || "lit") }, l)));
  const knownAs = el("input", { value: S.appKnownAs || "", placeholder: "the name acquaintances know (default: its name)" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const picked = (sel) => [...sel.selectedOptions].map((o) => o.value);
  const run = async () => {
    S.appPreviewProto = protoSel.value; S.appUnsaved = unsaved.value; S.appWearing = picked(wearing); S.appDisguises = picked(disguises);
    S.appTfs = picked(tfs); S.appLight = light.value; S.appKnownAs = knownAs.value;
    clear(out);
    let changes;
    if (unsaved.value.trim()) { try { changes = JSON.parse(unsaved.value); } catch (e) { out.append(el("p", { class: "error" }, `unsaved changes: not valid JSON (${e.message})`)); return; } }
    let r;
    try {
      r = await api("/api/appearance/preview", { prototype: protoSel.value, appearance: changes, wearing: S.appWearing, disguises: S.appDisguises,
        transformations: S.appTfs, light: light.value, known_as: knownAs.value || undefined, draft: useDraft.checked }, { quiet: true });
    } catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    appRenderPreview(out, r);
  };
  body.append(el("p", { class: "muted" }, "What players would read, from several points of view, against the live (or draft) definitions. Nothing is spawned, saved or drawn."),
    el("div", { class: "row" }, el("label", {}, "who ", protoSel), el("label", {}, " light ", light), el("label", {}, " draft definitions ", useDraft)),
    el("div", { class: "row" }, el("label", {}, "wearing ", wearing), el("label", {}, " disguises ", disguises), el("label", {}, " transformations ", tfs)),
    el("div", {}, unsaved), el("div", { class: "row" }, knownAs, el("button", { class: "primary", onclick: run }, "Preview")), out);
  protoSel.onchange = run;
  if (people.length) run();
}
function appRenderPreview(out, r) {
  if (r.problems && r.problems.length) out.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  const pre = (t) => el("pre", { class: "preview" }, t);
  out.append(el("h3", {}, `${r.short}${r.disguised ? " (disguised)" : ""} · ${r.light} light`),
    el("table", {}, el("tr", {}, ...["", "in the room", ""].map((h) => el("th", {}, h))),
      el("tr", {}, el("td", {}, "a stranger"), el("td", {}, r.room.stranger)),
      el("tr", {}, el("td", {}, "an acquaintance"), el("td", {}, r.room.acquaintance), el("td", { class: "muted" }, r.disguised ? "taken in by the disguise" : "")),
      el("tr", {}, el("td", {}, "an acquaintance who sees through it"), el("td", {}, r.room.discerning)),
      el("tr", {}, el("td", {}, "as a shape (dim light, a room away)"), el("td", {}, r.vague))),
    el("h4", {}, "look (a stranger)"), pre(r.look), el("h4", {}, "examine / inspect"), pre(r.examine),
    el("h4", {}, "look (an acquaintance)"), pre(r.acquaintance));
  if (r.disguised) out.append(el("h4", {}, "look (an acquaintance who sees through it)"), pre(r.discerning));
  if (r.equipment.length) {
    out.append(el("h4", {}, "Layers"), el("table", {}, el("tr", {}, ...["item", "worn as", "layer", "covers", "shows"].map((h) => el("th", {}, h))),
      ...r.equipment.map((w) => el("tr", {}, el("td", {}, w.item), el("td", {}, w.worn), el("td", {}, w.layer), el("td", {}, w.covers.join(" ")),
        el("td", { class: w.visible ? "" : "muted" }, w.visible ? "yes" : "hidden")))),
      el("p", { class: "muted" }, `covered parts: ${r.covered.join(", ") || "none"}`));
  }
}

// ---------------------------------------------------------------- companions
// Companions (0.26.0, docs/COMPANIONS.md): every companion definition is a
// global record (geography draft); the preview shows a template at a level,
// rebirth count and bond against the live or draft definitions (nothing is
// spawned); Live lists companions in the world (admins).
// (1.0.0) Parties: definitions (roles, reward types, the policy as global
// records in the geography draft), a reward-sharing simulator, and live
// parties with staff actions (admins; audited). docs/PARTIES.md
async function viewParties() {
  const v = clear($("view"));
  S.partyView = S.partyView || "definitions";
  const views = [["definitions", "Designer"], ["simulate", "Simulate rewards"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.partyView === id ? " active" : ""), onclick: () => { S.partyView = id; showTab("parties"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/parties/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Parties are not enabled (add the \"parties\" pack, or a party_policy of your own, to game.content_packs)."));
  ({ definitions: partyDefinitions, simulate: partySimulate, live: partyLive })[S.partyView](body, d);
}
function partyDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("party_policy", "default") }, "Policy…")));
  const pol = defs.policy || {};
  body.append(el("h3", {}, "Policy"), compTable([
    ["size", `${pol.max_size} (assistants ${pol.max_assistants}${pol.companions_count ? ", companions count" : ""})`],
    ["visibility", pol.visibility], ["invitations", `${pol.invite_seconds}s, ${pol.invite_rate}/min, ${pol.max_pending} waiting, ${pol.invite_cooldown}s after a decline`],
    ["leaving", `leader grace ${pol.leader_grace}s, members ${pol.member_grace || "never"}${pol.member_grace ? "s" : ""}, empty party ${pol.expire_seconds}s, ${pol.persistence}`],
    ["chat", `range ${pol.comm?.range}, instances ${pol.comm?.instances}, blocked by ${(pol.comm?.block_flags || []).join(", ") || "-"}`],
    ["permissions", Object.entries(pol.permissions || {}).map(([k, v]) => `${k}: ${v}`).join(", ")],
    ["members see", `location: ${pol.show_location}, resources: ${(pol.resources || []).join(", ") || "all"}, level: ${pol.level_stat || "-"}, ranks: ${pol.show_ranks}`],
    ["combat", `allies ${pol.allies}, friendly fire ${pol.friendly_fire}, follow ${pol.follow}, retreat ${pol.retreat}`],
    ["rewards", Object.entries(pol.rewards || {}).map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join("/") : v}`).join(", ")],
    ["loot", Object.entries(pol.loot || {}).map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join("/") : v}`).join(", ")],
    ["instances", Object.entries(pol.instances || {}).map(([k, v]) => `${k}: ${v}`).join(", ")]
  ]));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, v]) => `${k}: ${v.length ? v.join(", ") : "-"}`).join(" · ")}`));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "party_policy") continue;
    const list = defs[type] || [];
    const det = el("details", { open: true }, el("summary", {}, `${type.replace(/^party_/, "").replace(/_/g, " ")}s (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""),
      el("td", { class: "muted" }, type === "party_role" ? [x.abbrev, x.max != null && `at most ${x.max}`, x.default && "default"].filter(Boolean).join(", ")
        : [x.kind, x.target, x.amount != null && `${x.amount}${x.rule ? ` (${x.rule})` : ""}`, `per ${x.per || "defeat"}`, x.split === false ? "each" : "split", x.solo === false && "parties only"].filter(Boolean).join(", ")),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, "Roles are organizational labels: they restrict and grant nothing. Disable one with its record's \"enabled: false\"."));
}
function partySimulate(body, d) {
  const cols = ["name", "damage", "prevented", "healing", "taken", "support", "level", "idle", "present", "online"];
  S.partySim = S.partySim || [
    { name: "Tank", damage: 40, prevented: 120, healing: 0, taken: 300, support: 2, level: 20, idle: 0, present: true, online: true },
    { name: "Striker", damage: 260, prevented: 0, healing: 0, taken: 60, support: 0, level: 20, idle: 0, present: true, online: true },
    { name: "Healer", damage: 0, prevented: 0, healing: 280, taken: 20, support: 4, level: 18, idle: 0, present: true, online: true },
    { name: "Bystander", damage: 0, prevented: 0, healing: 0, taken: 0, support: 0, level: 5, idle: 900, present: true, online: true }];
  const pool = el("input", { type: "number", value: S.partyPool || 100, size: 6 });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const grid = el("table", {}, el("tr", {}, ...cols.map((c) => el("th", {}, c))), ...S.partySim.map((m, i) => el("tr", {}, ...cols.map((c) => {
    const isBool = c === "present" || c === "online";
    const inp = el("input", isBool ? { type: "checkbox", checked: m[c] !== false } : { value: m[c] ?? "", size: c === "name" ? 10 : 5 });
    inp.onchange = () => { S.partySim[i][c] = isBool ? inp.checked : (c === "name" ? inp.value : Number(inp.value)); };
    return el("td", {}, inp);
  }))));
  const out = el("div");
  const run = async () => {
    S.partyPool = pool.value;
    clear(out);
    let r;
    try { r = await api("/api/parties/simulate", { members: S.partySim, pool: Number(pool.value), draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const names = Object.keys(r.members);
    const methods = Object.keys(r.shares);
    out.append(compTable(names.map((n) => [n, r.members[n].score, r.members[n].excluded || "eligible", ...methods.map((m) => r.shares[m][n])]),
      ["member", "contribution", "status", ...methods]));
    out.append(el("p", { class: "muted" }, `Healing counts up to ${r.policy.heal_cap}× what the party lost; support up to ${r.policy.support_cap} actions × ${r.policy.support_value}; ` +
      `idle past ${r.policy.idle_seconds}s without contributing: excluded; ${r.level_stat ? `more than ${r.policy.level_gap} levels below the highest: ×${r.policy.level_penalty}` : "no level statistic: no level adjustment"}.`));
    if (r.rewards.length) out.append(el("p", {}, `Reward types granted on these shares: ${r.rewards.map((x) => `${x.name || x.id} (${x.kind} ${x.target || ""} ${x.amount ?? ""} per ${x.per || "defeat"})`).join(", ")}`));
  };
  body.append(el("p", { class: "muted" }, "How a defeat's rewards would be shared by each method (the pool is the party's part). Nothing in the world changes."),
    grid, el("div", { class: "toolbar" },
      el("button", { onclick: () => { S.partySim.push({ name: `member ${S.partySim.length + 1}`, present: true, online: true }); showTab("parties"); } }, "+ member"),
      el("label", {}, "pool ", pool), el("label", {}, useDraft, " draft"), el("button", { class: "primary", onclick: run }, "Simulate")), out);
  run();
}
function partyTable(rows, head) {
  const cell = (c) => el("td", {}, c == null ? "-" : (typeof c === "object" ? c : String(c)));
  return el("table", {}, head ? el("tr", {}, ...head.map((h) => el("th", {}, h))) : "", ...rows.map((r) => el("tr", {}, ...r.map(cell))));
}
async function partyLive(body) {
  let r;
  try { r = await get("/api/parties/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", { class: "muted" }, Object.entries(r.stats).map(([k, v]) => `${k} ${v}`).join(" · ")));
  if (r.problems.length) body.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  if (!r.parties.length) { body.append(el("p", {}, "No parties.")); return; }
  const detail = el("div");
  const show = async (id) => {
    clear(detail);
    const x = await get(`/api/parties/show?id=${encodeURIComponent(id)}`);
    const act = async (action, member) => {
      if (!confirm(`${action}${member ? ` ${member}` : ""} in ${x.name}?`)) return;
      await api("/api/parties/action", { id: x.id, action, member });
      showTab("parties");
    };
    detail.append(el("h3", {}, `${x.name} (${x.id})`),
      el("div", { class: "toolbar" }, el("button", { onclick: () => act("disband") }, "Disband"), el("button", { onclick: () => act("clear_marks") }, "Clear marks"),
        x.check ? el("button", { onclick: () => act("cancel_check") }, "Cancel ready check") : ""),
      partyTable(x.members.map((m) => [m.name, m.pos, m.role || "", m.online ? "online" : "away", m.follow || "", m.ready == null ? "" : String(m.ready),
        el("span", {}, m.pos !== "leader" ? el("button", { onclick: () => act("leader", m.id) }, "Make leader") : "", el("button", { onclick: () => act("kick", m.id) }, "Remove"))]),
      ["member", "position", "role", "", "following", "ready", ""]),
      el("p", { class: "muted" }, `loot ${x.loot} · rewards ${x.rewards} · ${x.visibility}${x.recruiting ? ` · recruiting: ${x.recruiting.note}` : ""}`),
      x.invites.length ? el("p", {}, `Invitations: ${x.invites.map((i) => `${i.target} by ${i.by_name}`).join(", ")}`) : "",
      x.rolls.length ? el("p", {}, `Rolls: ${x.rolls.map((r2) => `#${r2.n} ${r2.name} (${Object.keys(r2.answers).length}/${r2.eligible.length})`).join(", ")}`) : "",
      x.instances.length ? el("p", {}, `Instances: ${x.instances.map((i) => `${i.key} (${i.roster.length} on the roster${i.completed ? ", completed" : ""})`).join(", ")}`) : "",
      Object.keys(x.marks || {}).length ? el("p", {}, `Marks: ${Object.entries(x.marks).map(([k, m]) => `${k}: ${m.name || m.room} by ${m.by}`).join(", ")}`) : "",
      el("h4", {}, "Recent history"), el("ul", {}, ...x.history.map((h) => el("li", {}, `${new Date(h.t * 1000).toLocaleTimeString()} ${h.from ? `${h.from}: ` : ""}${h.text}`))));
  };
  body.append(partyTable(r.parties.map((x) => [x.name, x.leader, `${x.size} (${x.online} online)`, x.visibility, x.loot, x.rewards,
    el("button", { onclick: () => show(x.id) }, "Inspect")]), ["party", "leader", "members", "visibility", "loot", "rewards", ""]), detail);
}
async function viewCompanions() {
  const v = clear($("view"));
  S.compView = S.compView || "definitions";
  const views = [["definitions", "Designer"], ["preview", "Template preview"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.compView === id ? " active" : ""), onclick: () => { S.compView = id; showTab("companions"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/companions/defs");
  S.compDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Companions are not enabled (add the \"companions\" pack, or one of your own, to game.content_packs)."));
  ({ definitions: compDefinitions, preview: compPreview, live: compLive })[S.compView](body, d);
}
function compSummary(type, x) {
  switch (type) {
    case "companion_category": return [x.capacity && `capacity ${x.capacity}`, x.max_active != null && `${x.max_active} active`, x.temporary && "temporary", x.telepathic && "telepathic", x.recovery && `recovery ${x.recovery}`].filter(Boolean).join(", ");
    case "companion_template": return [x.category, x.inherits && `inherits ${x.inherits}`, x.proto, x.growth && `growth ${x.growth}`, (x.abilities || []).length && `${x.abilities.length} abilities`].filter(Boolean).join(", ");
    case "companion_acquisition": return [x.method, (x.templates || []).join("/"), (x.targets || []).join("/")].filter(Boolean).join(" · ");
    case "companion_evolution": return `${(x.from || []).join("/")} → ${x.to}${x.reversible ? " (reversible)" : ""}`;
    case "companion_ability": return [x.kind || "active", x.action && `action ${x.action}`, (x.mods || []).length && `${x.mods.length} modifiers`].filter(Boolean).join(", ");
    case "companion_recovery": return [x.outcome, x.delay && `${x.delay}s`, x.permanent && "permanent"].filter(Boolean).join(", ");
    case "companion_summon": return [x.template, x.duration && `${x.duration}s`, x.upkeep && `upkeep ${x.upkeep.amount} ${x.upkeep.resource}`].filter(Boolean).join(", ");
    case "companion_fusion": return `${x.kind || "fusion"}: ${(x.sources || []).join("/")}${x.result ? ` → ${x.result}` : ""}${x.item ? ` with ${x.item}` : ""}`;
    case "companion_breeding": return `${(x.templates || []).join("/")} → ${x.result || "-"}${x.egg ? ` (egg ${x.egg})` : ""}`;
    case "companion_storage": return [(x.rooms || []).join(" "), x.capacity && `${x.capacity} places`, x.fee && Object.entries(x.fee).map(([c, n]) => `${n} ${c}/day`).join(" ")].filter(Boolean).join(", ");
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function compDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("companion_policy", "default") }, "Policy…")));
  body.append(el("p", { class: "muted" }, `Modes: ${d.modes.join(", ")} · acquisition: ${d.methods.join(", ")} · defeat: ${d.outcomes.join(", ")}`));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "companion_policy") continue;
    const list = defs[type] || [];
    const det = el("details", { open: type === "companion_template" }, el("summary", {}, `${type.replace(/^companion_/, "").replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, compSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, type === "companion_template" ? el("button", { onclick: () => { S.compPreviewTemplate = x.id; S.compView = "preview"; showTab("companions"); } }, "Preview") : ""),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
}
function compTable(rows, head) {
  return el("table", {}, head ? el("tr", {}, ...head.map((h) => el("th", {}, h))) : "", ...rows.map((r) => el("tr", {}, ...r.map((c) => el("td", {}, c == null ? "-" : String(c))))));
}
function compRange(v) { return Array.isArray(v) ? (v.length > 1 ? `${v[0]}–${v[1]}` : String(v[0])) : String(v ?? "-"); }
function compTree(list, depth) {
  return el("ul", {}, ...(list || []).map((e) => el("li", {}, `${e.to_name || e.to} (${e.id})${e.reversible ? ", reversible" : ""}` +
    `${e.requires ? ` — needs ${JSON.stringify(e.requires)}` : ""}${e.cost_text && e.cost_text !== "nothing" ? `, costs ${e.cost_text}` : ""}` +
    `${(e.grants || []).length ? `, grants ${e.grants.join(", ")}` : ""}`, depth < 8 && e.next && e.next.length ? compTree(e.next, depth + 1) : "")));
}
function compPreview(body, d) {
  const defs = d.draft || d.live;
  const templates = defs.companion_template || [];
  if (!templates.length) { body.append(el("p", {}, "No companion templates.")); return; }
  const sel = el("select", {}, ...templates.map((t) => el("option", { value: t.id, selected: t.id === S.compPreviewTemplate }, `${t.name || t.id} (${t.id})`)));
  const level = el("input", { type: "number", min: 1, value: S.compLevel || 10, size: 5 });
  const rebirths = el("input", { type: "number", min: 0, value: S.compRebirths || 0, size: 3 });
  const ascension = el("input", { type: "number", min: 0, value: S.compAscension || 0, size: 3 });
  const bond = el("input", { type: "number", min: 0, value: S.compBond || 0, size: 5 });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    S.compPreviewTemplate = sel.value; S.compLevel = level.value; S.compRebirths = rebirths.value; S.compAscension = ascension.value; S.compBond = bond.value;
    clear(out);
    let r;
    try { r = await api("/api/companions/preview", { template: sel.value, level: Number(level.value), rebirths: Number(rebirths.value), ascension: Number(ascension.value), bond: Number(bond.value), draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    compRenderPreview(out, r);
  };
  body.append(el("div", { class: "row" }, el("label", {}, "template ", sel), el("label", {}, " level ", level), el("label", {}, " rebirths ", rebirths),
    el("label", {}, " ascension ", ascension), el("label", {}, " bond ", bond), el("label", {}, " draft definitions ", useDraft),
    el("button", { onclick: run }, "Preview")),
  el("p", { class: "muted" }, "Worked out from the definitions: nothing is spawned. Random growth shows its range."), out);
  sel.onchange = run;
  run();
}
function compRenderPreview(out, r) {
  const t = r.template;
  out.append(el("h3", {}, `${t.name || t.id} · ${r.category ? r.category.name || r.category.id : t.category} · level ${r.level}/${r.cap}`));
  if (t.inherits) out.append(el("p", { class: "muted" }, `inherits ${t.inherits}`));
  out.append(el("h4", {}, "Statistics"), compTable(Object.entries(r.statistics).map(([k, s]) => [k, compRange(s.start), compRange(s.at_level), compRange(s.per_level), s.cap ?? "-", s.training ?? "-"]),
    ["statistic", "level 1", `level ${r.level}`, "per level", "cap", "training"]));
  out.append(el("h4", {}, "Experience"), el("p", {}, `${r.total_xp} experience to reach level ${r.level}`),
    compTable(r.curve.slice(0, 20).map(([l, n]) => [`${l} → ${l + 1}`, n == null ? "-" : Math.round(n)]), ["level", "experience"]));
  out.append(el("h4", {}, "Evolution"), r.evolution.length ? compTree(r.evolution, 0) : el("p", { class: "muted" }, "no further forms"));
  out.append(el("h4", {}, `Abilities${r.slots != null ? ` (${r.slots} slots)` : ""}`), compTable(r.abilities.map((a) => [a.name, a.kind, a.action || "", a.starting ? "starting" : (a.learn ? JSON.stringify(a.learn) : "any time"), a.slots,
    (a.mods || []).map((m) => `${m.stat || m.resource} ${m.op || "+"}${m.value}`).join(" "), (a.mastery || []).map((m) => `${m.uses}: ${m.name || ""}`).join(", ")]),
  ["ability", "kind", "action", "learned", "slots", "modifiers", "mastery"]));
  if (r.bond) out.append(el("h4", {}, `Bond (max ${r.bond.max})`), compTable(r.bond.milestones.map((m) => [m.at, m.name || "", JSON.stringify(m.unlocks || {}), r.bond.at >= m.at ? "reached" : ""]), ["at", "milestone", "unlocks", ""]),
    el("p", { class: "muted" }, `gains: ${Object.entries(r.bond.gains || {}).map(([k, n]) => `${k} ${n}`).join(", ")} · losses: ${Object.entries(r.bond.losses || {}).map(([k, n]) => `${k} ${n}`).join(", ") || "none"}`));
  if (r.care.length) out.append(el("h4", {}, "Care"), compTable(r.care.map((c) => [c.name || c.id, c.max, `${c.decay}/hour`, c.low ?? "-", c.hours_to_low ?? "-", (c.foods || []).join(" ")]), ["need", "max", "falls", "low below", "hours to low", "foods"]));
  if (r.acquisition.length) out.append(el("h4", {}, "Acquisition"), compTable(r.acquisition.map((a) => [a.name || a.id, a.method, a.cost_text, (a.targets || []).join(" "), (a.npcs || []).join(" ") || a.station || ""]), ["", "method", "costs", "targets", "where"]));
  if (r.rebirth) out.append(el("p", {}, `Rebirth ${r.rebirth.count}/${r.rebirth.max || "∞"}: keeps ${Math.round((r.rebirth.retain || 0) * 100)}% of growth, +${Math.round((r.rebirth.growth_bonus || 0) * 100)}% growth each; costs ${r.rebirth.cost_text}`));
  if (r.ascension) out.append(el("p", {}, `Ascension tier ${r.ascension.tier}/${r.ascension.max || "∞"}: ${Object.entries(r.ascension.mods || {}).map(([k, n]) => `${k} +${n}`).join(", ") || "no modifiers"}; costs ${r.ascension.cost_text}`));
  if (r.recovery) out.append(el("p", {}, `Defeat: ${r.recovery.name || r.recovery.id} (${r.recovery.outcome}${r.recovery.delay ? `, ${r.recovery.delay}s` : ""})`));
  if (r.sync.length) out.append(el("p", {}, `Synchronization: ${r.sync.map((s) => `${s.name || s.id} (${s.duration}s${s.bond ? `, bond ${s.bond}` : ""})`).join("; ")}`));
  if (r.fusion.length) out.append(el("p", {}, `Fusion and augmentation: ${r.fusion.map((f) => compSummary("companion_fusion", f)).join("; ")}`));
  if (r.breeding.length) out.append(el("p", {}, `Breeding: ${r.breeding.map((b) => compSummary("companion_breeding", b)).join("; ")}`));
  out.append(el("h4", {}, "Body and appearance"), el("p", {}, `${r.appearance.name || r.appearance.prototype || "no prototype"}${r.appearance.description ? ` — ${r.appearance.description}` : ""}`),
    el("p", { class: "muted" }, `equipment slots: ${r.equipment.join(", ") || "none"}${(r.appearance.fx || []).length ? ` · effects ${r.appearance.fx.join(", ")}` : ""}${r.appearance.props ? ` · props ${JSON.stringify(r.appearance.props)}` : ""}`));
}
async function compLive(body, d) {
  let r;
  try { r = await get("/api/companions/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", { class: "muted" }, `${r.companions.length} companions · ${Object.entries(r.stats).map(([k, n]) => `${k} ${n}`).join(", ")}`),
    compTable(r.companions.map((c) => [c.id, c.name, c.template, c.owner || "-", c.status, c.mode, c.level, c.bond, c.room || "-", c.temporary ? "summoned" : "", (c.timers || []).join(" ")]),
      ["id", "name", "template", "owner", "status", "mode", "level", "bond", "room", "", "timers"]));
  void d;
}

// ---------------------------------------------------------------- presentation (1.0.0)
// Help files and categories, colour themes, message templates and prompts:
// records edited like every other (drafts, publishing, rollback), with live
// previews rendered by the server exactly as a player's client shows them.
async function viewPresentation() {
  const v = clear($("view"));
  S.presView = S.presView || "help";
  const views = [["help", "Help files"], ["categories", "Help categories"], ["themes", "Themes"], ["messages", "Messages"], ["prompt", "Prompt designer"], ["preview", "Output preview"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.presView === id ? " active" : ""), onclick: () => { S.presView = id; showTab("presentation"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/presentation/defs");
  S.presDefs = d;
  body.append(el("p", { class: "muted" }, d.can_edit ? "Edits are records in the geography draft: publish them from Drafts. Packs may also define help_topic, help_category, presentation_theme and message_template." :
    "Read-only: presentation records are global (admins edit them)."));
  ({ help: presHelp, categories: presCategories, themes: presThemes, messages: presMessages, prompt: presPrompt, preview: presOutput })[S.presView](body, d);
}
// Preview options (width, characters, screen reader, detail, theme) shared by every preview.
function presOptions(d, onchange) {
  S.presOpt = S.presOpt || { width: 80, charset: "unicode", screenreader: false, detail: "standard", theme: "default" };
  const o = S.presOpt;
  const theme = el("select", {}, ...Object.keys(d.themes).sort().map((t) => el("option", { value: t, selected: t === o.theme }, t)));
  const width = el("input", { type: "number", min: 40, max: 250, value: o.width, size: 4 });
  const charset = el("select", {}, ...["unicode", "ascii"].map((c) => el("option", { value: c, selected: c === o.charset }, c)));
  const detail = el("select", {}, ...["compact", "standard", "detailed"].map((c) => el("option", { value: c, selected: c === o.detail }, c)));
  const sr = el("input", { type: "checkbox", checked: o.screenreader });
  const changed = () => { Object.assign(o, { theme: theme.value, width: Number(width.value), charset: charset.value, detail: detail.value, screenreader: sr.checked }); onchange(); };
  [theme, width, charset, detail, sr].forEach((x) => x.addEventListener("change", changed));
  return el("div", { class: "row" }, el("label", {}, "theme ", theme), el("label", {}, " width ", width), el("label", {}, " characters ", charset),
    el("label", {}, " detail ", detail), el("label", {}, " screen reader ", sr));
}
async function presRender(out, req) {
  clear(out);
  let r;
  try { r = await api("/api/presentation/preview", Object.assign({}, S.presOpt, req), { quiet: true }); }
  catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
  // (text and colours as nodes: the Studio never inserts HTML)
  const pre = el("pre", { class: "terminal", style: `width:${r.width + 2}ch` }, ...r.segments.map(([t, css]) => css ? el("span", { style: css }, t) : t));
  out.append(pre);
}
function presHelp(body, d) {
  const q = el("input", { placeholder: "help <words>, as a player types it", value: S.presHelpQuery || "", size: 40 });
  const out = el("div");
  const run = () => { S.presHelpQuery = q.value; presRender(out, { kind: "help", query: q.value }); };
  q.addEventListener("keydown", (ev) => { if (ev.key === "Enter") run(); });
  const filter = el("input", { placeholder: "filter entries", size: 20 });
  const table = el("table");
  const fill = () => {
    clear(table).append(el("tr", {}, ...["entry", "category", "kind", "source", "who", "summary", ""].map((h) => el("th", {}, h))));
    for (const e of d.help.filter((x) => !filter.value || x.id.includes(filter.value) || x.summary.toLowerCase().includes(filter.value.toLowerCase()))) {
      table.append(el("tr", {}, el("td", {}, e.id), el("td", {}, e.category), el("td", {}, e.kind), el("td", {}, el("span", { class: "chip" }, e.source)),
        el("td", {}, e.permission), el("td", { class: "muted" }, e.summary.slice(0, 70)),
        el("td", {}, el("button", { onclick: () => { q.value = e.id; run(); } }, "Preview"),
          d.can_edit ? el("button", { onclick: () => statRecord("help_topic", e.id) }, e.source === "studio" ? "Edit" : "Override") : "")));
    }
  };
  filter.addEventListener("input", fill);
  body.append(presOptions(d, run), el("div", { class: "row" }, q, el("button", { onclick: run }, "Preview"),
    d.can_edit ? el("button", { onclick: () => formModal("New help file", [["id", ""]], (v) => statRecord("help_topic", v.id.trim().toLowerCase())) }, "+ new help file") : ""),
  out, el("h4", {}, `Entries (${d.help.length}): commands are generated from their metadata; topics come from the engine, packs and the Studio`), filter, table);
  fill(); run();
}
function presCategories(body, d) {
  const out = el("div");
  body.append(presOptions(d, () => {}), el("table", {}, el("tr", {}, ...["id", "title", "order", "entries", ""].map((h) => el("th", {}, h))),
    ...Object.entries(d.categories).map(([id, c]) => el("tr", {}, el("td", {}, id), el("td", {}, c.title), el("td", {}, String(c.order)),
      el("td", {}, String(d.help.filter((e) => e.category === id).length)),
      el("td", {}, el("button", { onclick: () => presRender(out, { kind: "help", query: id }) }, "Preview"),
        d.can_edit ? el("button", { onclick: () => statRecord("help_category", id) }, "Edit") : "")))),
  d.can_edit ? el("button", { onclick: () => formModal("New help category", [["id", ""]], (v) => statRecord("help_category", v.id.trim().toLowerCase())) }, "+ new category") : "", out);
}
function presThemes(body, d) {
  const names = Object.keys(d.themes).sort();
  S.presTheme = S.presTheme && d.themes[S.presTheme] ? S.presTheme : names[0];
  const sel = el("select", {}, ...names.map((n) => el("option", { value: n, selected: n === S.presTheme }, n)));
  const out = el("div");
  const inputs = {};
  const grid = el("div", { class: "fields" });
  const run = () => {
    const roles = {};
    for (const [r, i] of Object.entries(inputs)) if (i.value !== (d.themes[S.presTheme][r] || "")) roles[r] = i.value;
    presRender(out, { kind: "theme", theme: S.presTheme, roles });
  };
  const load = () => {
    S.presTheme = sel.value; clear(grid);
    for (const [r, help] of Object.entries(d.roles)) {
      const i = el("input", { value: d.themes[S.presTheme][r] || "", title: help });
      i.addEventListener("input", run); inputs[r] = i;
      grid.append(el("label", { title: help }, r), i);
    }
    run();
  };
  sel.onchange = load;
  body.append(presOptions(d, run), el("div", { class: "row" }, el("label", {}, "theme ", sel),
    d.can_edit ? el("button", { onclick: () => statRecord("presentation_theme", S.presTheme) }, "Save as record…") : "",
    d.can_edit ? el("button", { onclick: () => formModal("New theme", [["id", ""]], (v) => statRecord("presentation_theme", v.id.trim().toLowerCase())) }, "+ new theme") : ""),
  el("p", { class: "muted" }, "Each role is colour tags ({bold}{red}, {#ff8800}, {c208}). Edit them here to try them; a record keeps only the roles it changes from its base."),
  el("div", { class: "split" }, grid, out));
  load();
}
function presMessages(body, d) {
  const out = el("div");
  const text = el("textarea", { rows: 3, cols: 80 });
  let current = null;
  const run = () => presRender(out, { kind: "message", id: current, text: text.value });
  text.addEventListener("input", run);
  body.append(presOptions(d, run), el("table", {}, el("tr", {}, ...["id", "source", "text", ""].map((h) => el("th", {}, h))),
    ...Object.entries(d.messages).map(([id, m]) => el("tr", {}, el("td", {}, id), el("td", {}, el("span", { class: "chip" }, m.source)),
      el("td", { class: "muted" }, m.text), el("td", {}, el("button", { onclick: () => { current = id; text.value = m.text; run(); } }, "Try"),
        d.can_edit ? el("button", { onclick: () => statRecord("message_template", m.record) }, m.source === "studio" ? "Edit" : "Override") : "")))),
  el("h4", {}, "Try a message"), el("p", { class: "muted" }, "%{name} values are filled with samples; {@role} takes the theme's colour."), text, out);
}
function presPrompt(body, d) {
  const tpl = el("input", { size: 90, value: S.presPrompt || d.prompt.presets.standard });
  const out = el("div");
  const run = () => { S.presPrompt = tpl.value; presRender(out, { kind: "prompt", template: tpl.value }); };
  tpl.addEventListener("input", run);
  body.append(presOptions(d, run), el("div", { class: "row" }, ...Object.entries(d.prompt.presets).map(([n, t]) => el("button", { onclick: () => { tpl.value = t; run(); } }, n))),
    tpl, out, el("p", { class: "muted" }, "Players set theirs with 'prompt custom <template>'. Sections %{?token}...%{/} show only when the token has something to show. Sample values stand in for a character."),
    compTable(Object.entries(d.prompt.tokens).map(([k, h]) => [`%{${k}}`, h]), ["token", "shows"]));
  run();
}
function presOutput(body, d) {
  const kind = el("select", {}, ...["command", "text", "theme"].map((k) => el("option", { value: k }, k)));
  const input = el("textarea", { rows: 4, cols: 80 });
  input.value = S.presOutputText || "help newplayer";
  const out = el("div");
  const run = () => { S.presOutputText = input.value; presRender(out, kind.value === "command" ? { kind: "command", command: input.value } : { kind: kind.value, text: input.value }); };
  kind.onchange = run; input.addEventListener("input", run);
  body.append(presOptions(d, run), el("div", { class: "row" }, el("label", {}, "show ", kind)),
    el("p", { class: "muted" }, "command: a read-only screen (help ..., commands). text: any text with colour tags. theme: a sample screen."), input, out);
  run();
}
