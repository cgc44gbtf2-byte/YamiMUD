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
  ["economy", "Economy"], ["mechanisms", "Mechanisms"], ["environment", "Environment"], ["statistics", "Statistics"],
  ["drafts", "Drafts"]];
function renderTabs() {
  const nav = clear($("tabs"));
  for (const [id, label] of TABS) nav.append(el("button", { class: S.tab === id ? "active" : "", onclick: () => showTab(id) }, label));
}
function showTab(id) {
  S.tab = id; renderTabs(); clearInterval(S.poll); S.poll = null;
  ({ map: viewMap, objects: viewObjects, npcs: viewNpcs, dialogue: viewDialogue, quests: viewQuests, economy: viewEconomy,
     mechanisms: viewMechanisms, environment: viewEnvironment, statistics: viewStatistics, drafts: viewDrafts })[id]();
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
    el("div", { class: "row" }, el("button", { onclick: () => { S.statsView = "inspector"; S.statsEntity = id; showTab("statistics"); } }, "Statistics…")));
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

// ---------------------------------------------------------------- economy manager
async function viewEconomy() {
  const v = clear($("view"));
  const e = await get("/api/economy", { limit: 200 });
  v.append(el("div", { class: "toolbar" }, el("strong", {}, "Economy"), el("span", { class: "muted" }, `currencies: ${e.currencies.join(", ")} · ${e.total} shops`)));
  const t = el("table", {}, el("tr", {}, ...["shop", "where", "stock / price", "wallet", "spent / budget", "restock", ""].map((h) => el("th", {}, h))));
  for (const s of e.items) {
    t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); editShop(s); } }, s.name)), el("td", {}, s.where),
      el("td", {}, ...s.items.map((i) => el("div", {}, `${i.name || i.proto}: ${i.stock ?? "∞"}${i.max ? "/" + i.max : ""} @ ${i.price ?? "?"}${s.dynamic ? ` (×${i.supply})` : ""}`))),
      el("td", {}, s.own_money ? String(s.wallet) : "∞"), el("td", {}, s.budget ? `${s.spent}/${s.budget}` : "-"), el("td", {}, s.restock_every ? `every ${s.restock_every}s` : "-"),
      el("td", {}, s.limited || s.own_money ? el("button", { onclick: () => api("/api/economy/restock", { shop: s.key }).then(viewEconomy) }, "Restock now") : "")));
  }
  v.append(t, el("h3", {}, "Resource nodes"), el("table", {}, el("tr", {}, ...["area", "yields", "nodes", "quantity / max", "empty"].map((h) => el("th", {}, h))),
    ...e.resources.map((r) => el("tr", {}, el("td", {}, r.area), el("td", {}, r.yields), el("td", {}, String(r.nodes)), el("td", {}, `${r.quantity}/${r.max}`), el("td", {}, String(r.empty))))));
  const feed = el("table"); v.append(el("h3", {}, "Live activity"), feed);
  const refresh = async () => {
    const a = await get("/api/economy/activity", { limit: 50 });
    clear(feed).append(...a.events.map((x) => el("tr", {}, el("td", { class: "muted" }, x.at.slice(11, 19)), el("td", {}, x.event), el("td", {}, x.who || ""), el("td", {}, x.shop || x.item || ""), el("td", {}, x.total != null ? `${x.total} ${x.currency || ""}` : ""))));
  };
  refresh(); S.poll = setInterval(() => { if (S.tab === "economy") refresh(); }, 3000);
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
  S.poll = setInterval(() => { if (S.tab === "statistics" && S.statsView === "inspector" && S.statsEntity && !document.activeElement.closest("#view input, #view select")) load(); }, 3000);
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
